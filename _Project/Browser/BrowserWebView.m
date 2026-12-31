#import "BrowserWebView.h"
#import "BrowserHLSBridge.h"
#import "BrowserYouTubePlayer.h"
#import "BrowserYouTubePlayerView.h"

#import <dlfcn.h>
#import <objc/message.h>
#import <objc/runtime.h>

// Keep WebKit dynamically loaded, but use Objective-C calls for construction.
// A raw objc_msgSend function pointer hides alloc/new/init ownership from ARC.
@protocol BrowserWebViewInitializer
- (instancetype)initWithFrame:(CGRect)frame configuration:(id)configuration;
@end

@protocol BrowserUserScriptInitializer
- (instancetype)initWithSource:(NSString *)source injectionTime:(NSInteger)time forMainFrameOnly:(BOOL)mainFrameOnly inContentWorld:(id)world;
- (instancetype)initWithSource:(NSString *)source injectionTime:(NSInteger)time forMainFrameOnly:(BOOL)mainFrameOnly;
@end

NSErrorDomain const BrowserContentProcessErrorDomain = @"BrowserContentProcess";

static NSString * const kBrowserWebViewClassName = @"WKWebView";
static NSString * const kBrowserWebViewConfigurationClassName = @"WKWebViewConfiguration";
static NSString * const kBrowserWebsiteDataStoreClassName = @"WKWebsiteDataStore";
static NSString * const kBrowserUserContentControllerClassName = @"WKUserContentController";
static NSString * const kBrowserUserScriptClassName = @"WKUserScript";
static NSString * const kBrowserAdFilterOverrides = @"TVBlockAdsByHost";
static NSString * const kBrowserAdRuleList = @"TVBrowserAdsV3";
static const CFTimeInterval BrowserGridResourceCooldown = 60;
static char BrowserPageURLContext;
static char BrowserPageTitleContext;
static char BrowserPageHistoryContext;

static BOOL BrowserBilibiliPage(NSURL *url) {
    if (![url.scheme.lowercaseString isEqual:@"https"] || url.user || url.password ||
        (url.port && url.port.integerValue != 443)) return NO;
    return [@[@"www.bilibili.com", @"bilibili.com", @"m.bilibili.com", @"search.bilibili.com",
              @"space.bilibili.com", @"t.bilibili.com"] containsObject:url.host.lowercaseString];
}

static BOOL BrowserBilibiliVideo(NSURL *url) {
    if (!BrowserBilibiliPage(url) ||
        ![@[@"www.bilibili.com", @"bilibili.com", @"m.bilibili.com"] containsObject:url.host.lowercaseString]) return NO;
    NSString *path = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].percentEncodedPath;
    return path.length && [path rangeOfString:@"\\A/(?:video/(?:BV[a-zA-Z0-9]{10}|av[0-9]+)|bangumi/play/(?:ep|ss)[0-9]+)/?\\z"
                                       options:NSRegularExpressionSearch | NSCaseInsensitiveSearch].location == 0;
}

static BOOL BrowserBilibiliSameTabTarget(NSURL *url) {
    if (BrowserBilibiliVideo(url)) return YES;
    if (!BrowserBilibiliPage(url)) return NO;

    // A creator's space starts with a numeric UID, followed by optional sections.
    // Inspect the encoded path only, keeping the original URL for navigation.
    NSString *host = url.host.lowercaseString;
    NSString *path = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO].percentEncodedPath;
    if ([host isEqual:@"m.bilibili.com"] && [path hasPrefix:@"/space/"]) {
        path = [path substringFromIndex:@"/space".length];
    } else if (![host isEqual:@"space.bilibili.com"]) {
        return NO;
    }
    return path.length && [path rangeOfString:@"\\A/[1-9][0-9]*(?:/[A-Za-z0-9_-]+)*/?\\z"
                                       options:NSRegularExpressionSearch].location == 0;
}

static BOOL BrowserCanRetryYouTubePage(NSURL *url, NSURLRequest *request) {
    return [request.HTTPMethod isEqual:@"GET"] && (BrowserYouTubeIsListURL(url) || BrowserYouTubeVideoID(url, NULL));
}

static void BrowserEnsureWebKitRuntimeLoaded(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        if (NSClassFromString(kBrowserWebViewClassName) != Nil) {
            return;
        }

        NSArray<NSString *> *candidatePaths = @[
            @"/System/Library/Frameworks/WebKit.framework/WebKit",
            @"/System/Library/PrivateFrameworks/WebKit.framework/WebKit",
            @"/System/Library/StagedFrameworks/Safari/WebKit.framework/WebKit",
        ];

        for (NSString *candidatePath in candidatePaths) {
            if (dlopen(candidatePath.UTF8String, RTLD_NOW | RTLD_GLOBAL) != NULL && NSClassFromString(kBrowserWebViewClassName) != Nil) {
                break;
            }
        }
    });
}

static void BrowserPumpRunLoopUntil(BOOL *done) {
    while (!*done) {
        @autoreleasepool {
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        }
    }
}

static NSString *BrowserStringFromJavaScriptResult(id result) {
    if (result == nil || result == [NSNull null]) {
        return nil;
    }
    if ([result isKindOfClass:[NSString class]]) {
        return result;
    }
    if ([result respondsToSelector:@selector(stringValue)]) {
        return [result stringValue];
    }
    return [result description];
}

static BOOL BrowserSelectorNameMatchesMediaFilter(NSString *selectorName) {
    static NSArray<NSString *> *keywords = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        keywords = @[
            @"mediasource",
            @"managedmediasource",
            @"sourcebuffer",
            @"media",
            @"video",
            @"inline",
            @"autoplay",
            @"fullscreen",
            @"pictureinpicture",
            @"airplay",
            @"webm",
            @"vp9",
            @"av1",
            @"hls",
            @"mse",
            @"codec",
        ];
    });

    NSString *lowercaseSelectorName = selectorName.lowercaseString;
    for (NSString *keyword in keywords) {
        if ([lowercaseSelectorName containsString:keyword]) {
            return YES;
        }
    }
    return NO;
}

static NSArray<NSString *> *BrowserFilteredSelectorNamesForClass(Class klass) {
    if (klass == Nil) {
        return @[];
    }

    NSMutableOrderedSet<NSString *> *selectorNames = [NSMutableOrderedSet orderedSet];
    for (Class currentClass = klass; currentClass != Nil && currentClass != [NSObject class]; currentClass = class_getSuperclass(currentClass)) {
        unsigned int methodCount = 0;
        Method *methods = class_copyMethodList(currentClass, &methodCount);
        for (unsigned int methodIndex = 0; methodIndex < methodCount; methodIndex += 1) {
            SEL selector = method_getName(methods[methodIndex]);
            NSString *selectorName = NSStringFromSelector(selector);
            if (selectorName.length > 0 && BrowserSelectorNameMatchesMediaFilter(selectorName)) {
                [selectorNames addObject:selectorName];
            }
        }
        free(methods);
    }

    return [selectorNames.array sortedArrayUsingSelector:@selector(localizedCaseInsensitiveCompare:)];
}

static NSString *BrowserGetterNameFromSetterName(NSString *setterName) {
    if (![setterName hasPrefix:@"set"] || ![setterName hasSuffix:@":"] || setterName.length <= 4) {
        return nil;
    }

    NSString *propertyStem = [setterName substringWithRange:NSMakeRange(3, setterName.length - 4)];
    if (propertyStem.length == 0) {
        return nil;
    }

    NSString *firstCharacter = [[propertyStem substringToIndex:1] lowercaseString];
    if (propertyStem.length == 1) {
        return firstCharacter;
    }

    return [firstCharacter stringByAppendingString:[propertyStem substringFromIndex:1]];
}

static NSString *BrowserBooleanValueDescriptionForObjectAndSelector(id object, NSString *selectorName) {
    if (object == nil || selectorName.length == 0) {
        return nil;
    }

    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) {
        return nil;
    }

    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (signature == nil || signature.numberOfArguments != 2) {
        return nil;
    }

    const char *returnType = signature.methodReturnType;
    if (returnType == NULL) {
        return nil;
    }

    if (returnType[0] != 'B' && returnType[0] != 'c') {
        return nil;
    }

    BOOL value = ((BOOL (*)(id, SEL))objc_msgSend)(object, selector);
    return value ? @"YES" : @"NO";
}

static id BrowserObjectResultForGetter(id object, NSString *selectorName) {
    if (object == nil || selectorName.length == 0) {
        return nil;
    }

    SEL selector = NSSelectorFromString(selectorName);
    if (![object respondsToSelector:selector]) {
        return nil;
    }

    NSMethodSignature *signature = [object methodSignatureForSelector:selector];
    if (signature == nil || signature.numberOfArguments != 2) {
        return nil;
    }

    const char *returnType = signature.methodReturnType;
    if (returnType == NULL || returnType[0] != '@') {
        return nil;
    }

    return ((id (*)(id, SEL))objc_msgSend)(object, selector);
}

static NSString *BrowserPreviewString(NSString *string, NSUInteger maxLength) {
    if (string.length <= maxLength) {
        return string;
    }
    return [[string substringToIndex:maxLength] stringByAppendingString:@"\n…"];
}

static NSString *BrowserStringValueForKnownSelectors(id object, NSArray<NSString *> *selectorNames) {
    for (NSString *selectorName in selectorNames) {
        id result = BrowserObjectResultForGetter(object, selectorName);
        if (result == nil || result == [NSNull null]) {
            continue;
        }
        NSString *stringResult = nil;
        if ([result isKindOfClass:[NSString class]]) {
            stringResult = result;
        } else if ([result respondsToSelector:@selector(stringValue)]) {
            stringResult = [result stringValue];
        } else {
            stringResult = [result description];
        }

        if (stringResult.length > 0) {
            return stringResult;
        }
    }
    return nil;
}

static NSArray<NSDictionary<NSString *, NSString *> *> *BrowserFeatureEntriesForPreferences(id preferences) {
    if (preferences == nil) {
        return @[];
    }

    NSArray<NSString *> *collectionSelectors = @[
        @"_experimentalFeatures",
        @"_internalDebugFeatures",
        @"_features",
    ];

    NSMutableArray<NSDictionary<NSString *, NSString *> *> *entries = [NSMutableArray array];
    for (NSString *collectionSelectorName in collectionSelectors) {
        id collection = BrowserObjectResultForGetter(preferences, collectionSelectorName);
        if (![collection conformsToProtocol:@protocol(NSFastEnumeration)]) {
            continue;
        }

        for (id feature in collection) {
            NSString *name = BrowserStringValueForKnownSelectors(feature, @[@"name", @"key", @"identifier", @"title", @"details"]);
            if (name.length == 0) {
                continue;
            }

            NSString *lowercaseName = name.lowercaseString;
            if (![lowercaseName containsString:@"media"] &&
                ![lowercaseName containsString:@"source"] &&
                ![lowercaseName containsString:@"vp9"] &&
                ![lowercaseName containsString:@"av1"] &&
                ![lowercaseName containsString:@"webm"] &&
                ![lowercaseName containsString:@"video"] &&
                ![lowercaseName containsString:@"mse"] &&
                ![lowercaseName containsString:@"managed"]) {
                continue;
            }

            NSString *enabledValue = BrowserBooleanValueDescriptionForObjectAndSelector(feature, @"enabled");
            if (enabledValue == nil) {
                enabledValue = BrowserBooleanValueDescriptionForObjectAndSelector(feature, @"isEnabled");
            }
            if (enabledValue == nil) {
                enabledValue = @"unknown";
            }

            NSString *key = BrowserStringValueForKnownSelectors(feature, @[@"key", @"identifier"]);
            NSString *source = [collectionSelectorName stringByReplacingOccurrencesOfString:@"_" withString:@""];
            [entries addObject:@{
                @"source": source ?: @"features",
                @"name": name,
                @"enabled": enabledValue,
                @"key": key ?: @"",
            }];
        }
    }

    return entries;
}

static void BrowserSetBooleanSelectorIfAvailable(id object, NSString *selectorName, BOOL value) {
    if (object == nil || selectorName.length == 0) {
        return;
    }

    SEL selector = NSSelectorFromString(selectorName);
    if ([object respondsToSelector:selector]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(object, selector, value);
    }
}

static void BrowserConfigurePrivateMediaPreferences(id configuration) {
    if (configuration == nil) {
        return;
    }

    SEL preferencesSelector = NSSelectorFromString(@"preferences");
    if (![configuration respondsToSelector:preferencesSelector]) {
        return;
    }

    id preferences = ((id (*)(id, SEL))objc_msgSend)(configuration, preferencesSelector);
    if (preferences == nil) {
        return;
    }

    BrowserSetBooleanSelectorIfAvailable(preferences, @"_setMediaSourceEnabled:", YES);
    BrowserSetBooleanSelectorIfAvailable(preferences, @"_setManagedMediaSourceEnabled:", YES);
    BrowserSetBooleanSelectorIfAvailable(preferences, @"_setMediaCapabilityGrantsEnabled:", YES);
    BrowserSetBooleanSelectorIfAvailable(preferences, @"_setVideoQualityIncludesDisplayCompositingEnabled:", YES);
}

static NSString *BrowserYouTubeRequestCaptureScript(void) {
    return
    @"(function(){"
        "if (window.__browserYouTubeHookInstalled) { return; }"
        "window.__browserYouTubeHookInstalled = true;"
        "window.__browserYouTubeIntegrity = window.__browserYouTubeIntegrity || {};"
        "function assignIfPresent(key, value) {"
            "if (value === undefined || value === null) { return; }"
            "var stringValue = String(value || '');"
            "if (!stringValue) { return; }"
            "window.__browserYouTubeIntegrity[key] = stringValue;"
        "}"
        "function capturePayload(payload) {"
            "try {"
                "if (!payload || typeof payload !== 'object') { return; }"
                "if (payload.serviceIntegrityDimensions) {"
                    "assignIfPresent('poToken', payload.serviceIntegrityDimensions.poToken || payload.serviceIntegrityDimensions.po_token);"
                "}"
                "if (payload.context && payload.context.serviceIntegrityDimensions) {"
                    "assignIfPresent('poToken', payload.context.serviceIntegrityDimensions.poToken || payload.context.serviceIntegrityDimensions.po_token);"
                "}"
                "if (payload.context && payload.context.client) {"
                    "assignIfPresent('requestClientName', payload.context.client.clientName);"
                    "assignIfPresent('requestClientVersion', payload.context.client.clientVersion);"
                "}"
            "} catch (error) {}"
        "}"
        "function toHeaderObject(headers) {"
            "var result = {};"
            "try {"
                "if (!headers) { return result; }"
                "if (typeof Headers !== 'undefined' && headers instanceof Headers) {"
                    "headers.forEach(function(value, key) { result[String(key)] = String(value); });"
                    "return result;"
                "}"
                "if (Array.isArray(headers)) {"
                    "headers.forEach(function(entry) {"
                        "if (Array.isArray(entry) && entry.length >= 2) { result[String(entry[0])] = String(entry[1]); }"
                    "});"
                    "return result;"
                "}"
                "if (typeof headers === 'object') {"
                    "Object.keys(headers).forEach(function(key) { result[String(key)] = String(headers[key]); });"
                "}"
            "} catch (error) {}"
            "return result;"
        "}"
        "function rememberRequest(url, body, headers, transport) {"
            "try {"
                "var integrity = window.__browserYouTubeIntegrity;"
                "integrity.lastPlayerRequestURL = String(url || '');"
                "integrity.lastPlayerRequestBody = String(body || '');"
                "integrity.lastPlayerRequestHeaders = JSON.stringify(headers || {});"
                "integrity.lastPlayerRequestTransport = String(transport || '');"
                "if (!integrity.firstPlayerRequestURL) {"
                    "integrity.firstPlayerRequestURL = integrity.lastPlayerRequestURL;"
                    "integrity.firstPlayerRequestBody = integrity.lastPlayerRequestBody;"
                    "integrity.firstPlayerRequestHeaders = integrity.lastPlayerRequestHeaders;"
                    "integrity.firstPlayerRequestTransport = integrity.lastPlayerRequestTransport;"
                "}"
            "} catch (error) {}"
        "}"
        "function captureBodyStringAsync(source, bodyString, headers, transport) {"
            "try {"
                "if (bodyString && bodyString !== '[object ReadableStream]') {"
                    "rememberRequest(source.url || '', bodyString, headers || {}, transport || '');"
                    "try { capturePayload(JSON.parse(bodyString)); } catch (error) {}"
                    "return;"
                "}"
                "if (source && typeof source.clone === 'function' && typeof source.text === 'function') {"
                    "source.clone().text().then(function(text) {"
                        "rememberRequest(source.url || '', text || '', headers || {}, transport || '');"
                        "try { capturePayload(JSON.parse(text || '')); } catch (error) {}"
                    "}).catch(function(){});"
                "}"
            "} catch (error) {}"
        "}"
        "function captureRequest(input, init) {"
            "try {"
                "var url = '';"
                "if (typeof input === 'string') { url = input; }"
                "else if (input && typeof input.url === 'string') { url = input.url; }"
                "if (url.indexOf('/youtubei/v1/player') === -1) { return; }"
                "var body = (init && init.body) || (input && input.body) || null;"
                "var bodyString = '';"
                "if (typeof body === 'string') { bodyString = body; }"
                "else if (body && typeof body === 'object' && typeof body.toString === 'function') { bodyString = String(body); }"
                "var headers = toHeaderObject((init && init.headers) || (input && input.headers) || null);"
                "rememberRequest(url, bodyString, headers, 'fetch');"
                "captureBodyStringAsync((input && typeof input.clone === 'function') ? input : null, bodyString, headers, 'fetch');"
                "if (typeof bodyString !== 'string' || !bodyString || bodyString === '[object ReadableStream]') { return; }"
                "try { capturePayload(JSON.parse(bodyString)); } catch (error) {}"
            "} catch (error) {}"
        "}"
        "function captureXHRRequest(xhr, body) {"
            "try {"
                "var url = String((xhr && xhr.__browserYouTubeURL) || '');"
                "if (url.indexOf('/youtubei/v1/player') === -1) { return; }"
                "var bodyString = '';"
                "if (typeof body === 'string') { bodyString = body; }"
                "else if (body && typeof body === 'object' && typeof body.toString === 'function') { bodyString = String(body); }"
                "var headers = xhr && xhr.__browserYouTubeHeaders ? xhr.__browserYouTubeHeaders : {};"
                "rememberRequest(url, bodyString, headers, 'xhr');"
                "if (typeof bodyString !== 'string' || !bodyString) { return; }"
                "try { capturePayload(JSON.parse(bodyString)); } catch (error) {}"
            "try { capturePayload(JSON.parse(body)); } catch (error) {}"
            "} catch (error) {}"
        "}"
        "var cfg = (window.ytcfg && window.ytcfg.data_) || {};"
        "assignIfPresent('poToken', cfg.PO_TOKEN || cfg.po_token || cfg.POTOKEN);"
        "if (cfg.SERVICE_INTEGRITY_DIMENSIONS) {"
            "assignIfPresent('poToken', cfg.SERVICE_INTEGRITY_DIMENSIONS.poToken || cfg.SERVICE_INTEGRITY_DIMENSIONS.po_token);"
        "}"
        "if (cfg.WEB_PLAYER_CONTEXT_CONFIGS) {"
            "var watchConfig = cfg.WEB_PLAYER_CONTEXT_CONFIGS.WEB_PLAYER_CONTEXT_CONFIG_ID_KEVLAR_WATCH || {};"
            "if (watchConfig.serviceIntegrityDimensions) {"
                "assignIfPresent('poToken', watchConfig.serviceIntegrityDimensions.poToken || watchConfig.serviceIntegrityDimensions.po_token);"
            "}"
        "}"
        "if (window.fetch) {"
            "var originalFetch = window.fetch;"
            "window.fetch = function(input, init) {"
                "captureRequest(input, init);"
                "return originalFetch.apply(this, arguments);"
            "};"
        "}"
        "if (window.XMLHttpRequest && window.XMLHttpRequest.prototype) {"
            "var originalOpen = window.XMLHttpRequest.prototype.open;"
            "var originalSend = window.XMLHttpRequest.prototype.send;"
            "var originalSetRequestHeader = window.XMLHttpRequest.prototype.setRequestHeader;"
            "window.XMLHttpRequest.prototype.open = function(method, url) {"
                "this.__browserYouTubeURL = String(url || '');"
                "this.__browserYouTubeHeaders = {};"
                "return originalOpen.apply(this, arguments);"
            "};"
            "window.XMLHttpRequest.prototype.setRequestHeader = function(key, value) {"
                "try {"
                    "if (!this.__browserYouTubeHeaders) { this.__browserYouTubeHeaders = {}; }"
                    "this.__browserYouTubeHeaders[String(key)] = String(value);"
                "} catch (error) {}"
                "return originalSetRequestHeader.apply(this, arguments);"
            "};"
            "window.XMLHttpRequest.prototype.send = function(body) {"
                "captureXHRRequest(this, body);"
                "return originalSend.apply(this, arguments);"
            "};"
        "}"
    "})();";
}

static NSString *BrowserAdFilterHost(NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    if (![scheme isEqualToString:@"http"] && ![scheme isEqualToString:@"https"]) return nil;
    NSString *host = url.host.lowercaseString;
    if ([host hasSuffix:@"."]) host = [host substringToIndex:host.length - 1];
    if (!host.length) return nil;
    // The watch page and embedded player share one site setting.
    if ([@[@"www.youtube.com", @"m.youtube.com", @"youtu.be"] containsObject:host]) return @"youtube.com";
    return host;
}

static BOOL BrowserYouTubeAdBlockingEnabled(void) {
    return [BrowserWebView adBlockingEnabledForURL:[NSURL URLWithString:@"https://www.youtube.com/"]];
}

static id BrowserContentController(id configuration) {
    Class userContentControllerClass = NSClassFromString(kBrowserUserContentControllerClassName);
    SEL userContentControllerGetter = NSSelectorFromString(@"userContentController");
    SEL setUserContentControllerSelector = NSSelectorFromString(@"setUserContentController:");
    id userContentController = nil;
    if ([configuration respondsToSelector:userContentControllerGetter]) {
        userContentController = ((id (*)(id, SEL))objc_msgSend)(configuration, userContentControllerGetter);
    }

    if (!userContentController && userContentControllerClass && [configuration respondsToSelector:setUserContentControllerSelector]) {
        userContentController = [userContentControllerClass new];
        ((void (*)(id, SEL, id))objc_msgSend)(configuration, setUserContentControllerSelector, userContentController);
    }
    return userContentController;
}

static NSString *BrowserScriptResource(NSString *name) {
    NSURL *url = [[NSBundle bundleForClass:BrowserWebView.class] URLForResource:name withExtension:@"js"];
    return url ? [NSString stringWithContentsOfURL:url encoding:NSUTF8StringEncoding error:nil] : nil;
}

static void BrowserInstallUserScript(id userContentController, NSString *source, BOOL mainFrameOnly) {
    Class userScriptClass = NSClassFromString(kBrowserUserScriptClassName);
    SEL addUserScriptSelector = NSSelectorFromString(@"addUserScript:");
    SEL userScriptInitializer = @selector(initWithSource:injectionTime:forMainFrameOnly:);
    if (userContentController == nil ||
        ![userContentController respondsToSelector:addUserScriptSelector] ||
        ![userScriptClass instancesRespondToSelector:userScriptInitializer]) {
        return;
    }

    id userScript = [(id<BrowserUserScriptInitializer>)[userScriptClass alloc]
        initWithSource:source injectionTime:0 forMainFrameOnly:mainFrameOnly];
    if (userScript != nil) {
        ((void (*)(id, SEL, id))objc_msgSend)(userContentController, addUserScriptSelector, userScript);
    }
}

// The page can paint its unsupported player before the native embed gets its
// first layout. Keep the slot measurable, including when YouTube replaces it.
// This script only runs in the browsing tab, never in the playback web view.
static NSString *BrowserYouTubeWatchCoverScript(void) {
    return @"(()=>{"
        "if(!['https://www.youtube.com','https://youtube.com','https://m.youtube.com'].includes(location.origin))return;"
        "const style=document.createElement('style'),leaving=document.createElement('style');"
        "const hidden='{opacity:0!important;pointer-events:none!important;transition:none!important}';"
        // YouTube mounts the desktop player outside the watch layout first.
        // Its initial box and black backdrop can both move when columns appear.
        "const temporary='body>#player>#player-wrap';"
        "style.textContent='#movie_player,'+temporary+hidden+"
            "'#player-api,#player-container-inner,#player-container-id,ytd-player{background-color:black!important}';"
        "let current,timeout,returnedList,expired=false,attempted=false;"
        // A same-document Back can leave the original player in the list.
        // It may even finish buffering after WebKit resumes the browsing tab.
        "const listPath=/^\\/(?:$|results$|playlist$|feed(?:\\/|$)|@|channel\\/|c\\/|user\\/)/;"
        "const preview='ytd-video-preview,#video-preview,yt-lockup-view-model," BROWSER_YOUTUBE_CARD_SELECTOR "';"
        "const excluded='ytd-miniplayer,'+preview;"
        "const watchRoot=id=>document.querySelector('ytd-watch-flexy[video-id='+CSS.escape(id)+']');"
        "const protection=window[Symbol.for('com.hhq365.tvbro.protection')];"
        "const findPlayer=root=>[...root.querySelectorAll('#movie_player')].find(p=>!p.closest(excluded));"
        // The URL changes before the old watch tree disappears. Cover that
        // tree through its last paint, including a replacement or mini player.
        "leaving.textContent=':is(ytd-watch-flexy #movie_player,ytd-watch-flexy #player-container-inner,"
            "ytd-watch-flexy ytd-player,ytd-miniplayer,#player-container-id,'+temporary+'):not(:is('+preview+') *)'+hidden;"
        // The watch player can start while we wait for the account's resume
        // position. Silence it without pausing it or changing YouTube's clock.
        "const restoreSound=new Set(),proto=HTMLMediaElement.prototype,play=proto.play;"
        // Capture the adapter's accessors so changes follow its active decoder.
        "const muted=Object.getOwnPropertyDescriptor(proto,'muted');"
        "const watchMedia='#movie_player,'+temporary;"
        "function isWatchMedia(media){"
            "return (media.closest(watchMedia) || (!media.isConnected && media.matches('.html5-main-video'))) && !media.closest(preview);"
        "}"
        "function silence(media,wantsSound=false){"
            "const silent=muted.get.call(media);"
            "if(!silent || wantsSound)restoreSound.add(media);"
            "if(!silent)muted.set.call(media,true);"
        "}"
        "function uncover(){"
            "style.remove();"
            "for(const media of restoreSound)muted.set.call(media,false);"
            "restoreSound.clear();"
        "}"
        // YouTube can unmute and call play in the same task. WebKit may
        // already be outputting audio by the time either event is delivered.
        "function covered(media){"
            "if(location.pathname!=='/watch' || !isWatchMedia(media))return false;"
            "update();"
            "return current && !expired;"
        "}"
        "function beforePlay(media){if(covered(media))silence(media)}"
        "window[Symbol.for('com.hhq365.tvbro.beforeWatchPlay')]=beforePlay;"
        "proto.play=function(){beforePlay(this);return play.apply(this,arguments)};"
        // Remember the page's latest mute preference, including an explicit
        // mute while hidden. Only restore sound if the page requested it.
        "if(muted?.set && muted.configurable)Object.defineProperty(proto,'muted',{...muted,set(value){"
            "if(!value && covered(this))return silence(this,true);"
            "restoreSound.delete(this);muted.set.call(this,value);"
        "}});"
        "function pauseWatchMedia(media){"
            "if(!media.closest(watchMedia+',ytd-miniplayer') || media.closest(preview))return;"
            "protection?.stopForList(media);"
            "media.autoplay=false;media.pause();"
        "}"
        "function stopWatch(){"
            "const player=document.getElementById('movie_player');"
            "if(player && !player.closest(preview)){try{player.pauseVideo?.()}catch{}}"
            "document.querySelectorAll('video,audio').forEach(pauseWatchMedia);"
            "for(const media of restoreSound)if(!media.isConnected)media.pause();"
        "}"
        "function guardPlayback({target,type}){"
            "if(!(target instanceof HTMLMediaElement))return;"
            "if(location.pathname==='/watch' && isWatchMedia(target)){"
                // Same-document navigation may start playback before yt-navigate-finish.
                "update();"
                "if(type==='play'||type==='playing')protection?.started(target);"
                "if(current && !expired)silence(target);"
            "}else if(returnedList===location.pathname && (type==='play'||type==='playing'))pauseWatchMedia(target);"
        "}"
        "for(const type of ['loadstart','play','playing','volumechange'])document.addEventListener(type,guardPlayback,true);"
        "function update(attached=false){"
            "const url=new URL(location.href),ids=url.searchParams.getAll('v');"
            "const id=!url.username && !url.password && url.pathname==='/watch' && ids.length===1 && /^[a-zA-Z0-9_-]{11}$/.test(ids[0]) ? ids[0] : null;"
            "if(returnedList && returnedList!==url.pathname){returnedList=null;leaving.remove()}"
            "if(id!==current){"
                "if(current && !id && listPath.test(url.pathname)){"
                    "returnedList=url.pathname;document.documentElement?.append(leaving);"
                "}"
                "window[Symbol.for('com.hhq365.tvbro.watchPage')]?.leave();"
                "protection?.navigate(current,id,!!returnedList);"
                "clearTimeout(timeout);current=id;expired=false;attempted=false;"
                "if(!id){if(returnedList)stopWatch();uncover();return;}"
                // If no player can take over, leave the original page usable.
                "timeout=setTimeout(reveal,10000);"
            "}"
            "if(!id)return;"
            "if(attached){clearTimeout(timeout);expired=false;if(attached==='retry')timeout=setTimeout(reveal,10000);}"
            "if(!expired && !style.isConnected && document.documentElement){"
                "document.documentElement.append(style);"
                "for(const media of document.querySelectorAll('video,audio'))if(isWatchMedia(media))silence(media);"
            "}"
        "}"
        // Probe the actual watch slot independently of the playback clock.
        // The temporary player may already have the correct resume position.
        "window[Symbol.for('com.hhq365.tvbro.watchFrame')]=expected=>{"
            "if(attempted&&expired)return 'expired';"
            "if(returnedList || (location.pathname==='/watch' && current!==expected))return null;"
            "const scope=watchRoot(expected)||document;"
            "for(const selector of ['#movie_player','#player-container-inner','#player-container-id']){"
                "for(const p of scope.querySelectorAll(selector)){"
                    "if(p.closest(temporary+','+excluded))continue;"
                    "const owner=p.closest('ytd-watch-flexy[video-id]');"
                    "if(owner && owner.getAttribute('video-id')!==expected)continue;"
                    "const r=p.getBoundingClientRect();"
                    "if(r.width<100 || r.height<60 || (r.width>=innerWidth-1 && r.height>=innerHeight-1))continue;"
                    "const masthead=document.querySelector('#masthead-container,ytm-mobile-topbar-renderer');"
                    "return [r.left+scrollX,r.top+scrollY,r.width,r.height,innerWidth,masthead?.getBoundingClientRect().bottom||0];"
                "}"
            "}"
            "return null;"
        "};"
        // On tvOS the watch page can receive the account's start position but
        // never load media metadata. Only trust the current video's response.
        // Keep an incomplete or invalid position distinct from a zero start.
        "function configuredStart(response){"
            "const details=response?.videoDetails,config=response?.playerConfig?.playbackStartConfig;"
            "if(details?.videoId!==current || !response.playerConfig || !(Number(details.lengthSeconds)>0))return null;"
            "if(!config)return 0;"
            "const value=config.startSeconds ?? config.startPosition?.streamTimeMillis;"
            "if(typeof value!=='number' && !(typeof value==='string' && /^\\d+$/.test(value)))return null;"
            "const seconds=Math.floor(config.startSeconds==null ? value/1000 : Number(value));"
            "return Number.isSafeInteger(seconds) && seconds>=0 && seconds<Number(details.lengthSeconds) ? seconds : null;"
        "}"
        "function reveal(){clearTimeout(timeout);expired=true;uncover();return 'page'}"
        "window[Symbol.for('com.hhq365.tvbro.protectedStatus')]=(expected,requested,linkStart)=>{"
            "update();"
            "if(!expired || current!==expected)return 'stop';"
            "const p=findPlayer(watchRoot(current)||document);"
            "const start=linkStart>=0?linkStart:configuredStart(p?.getPlayerResponse?.())||null;"
            "return protection?.check(expected,p,requested,performance.now(),start);"
        "};"
        "window[Symbol.for('com.hhq365.tvbro.watchPlayer')]=(expected,restore=false,requested=false,resume=0,linkStart=-1,clockFloor=0)=>{"
            "update();"
            "if(current!==expected)return 'wait';"
            "if(restore){"
                "reveal();"
                // Only forward a Play that arrived in the embed while the
                // original page was suspended. Never start a restored tab.
                "if(restore==='play' && !document.hidden){"
                    "const p=findPlayer(watchRoot(current)||document);"
                    "const r=p?.getPlayerResponse?.(),id=p?.getVideoData?.()?.video_id;"
                    "if((!id || id===expected) && r?.videoDetails?.videoId===expected &&"
                        "r.playabilityStatus?.status==='OK' && p.getPlayerState?.()!==1){"
                        "protection?.started(p.querySelector('video.html5-main-video')||p.querySelector('video'));"
                        "p.playVideo?.();"
                    "}"
                "}"
                "return 'page';"
            "}"
            // A parked tab can finish loading long before its first foreground
            // player request. Give it the same window to find a usable slot.
            "if(!attempted){"
                "attempted=true;expired=false;clearTimeout(timeout);timeout=setTimeout(reveal,10000);update();"
            "}"
            "if(expired)return 'page';"
            "const watch=watchRoot(current);"
            "const p=(watch && findPlayer(watch)) || findPlayer(document);"
            "if(!p?.getBoundingClientRect().width)return 'wait';"
            "const owner=p.closest('ytd-watch-flexy[video-id]');"
            "if(owner && owner.getAttribute('video-id')!==current)return 'wait';"
            "const response=p.getPlayerResponse?.(),details=response?.videoDetails,data=p.getVideoData?.();"
            "const ids=[data?.video_id,details?.videoId];"
            "if(ids.some(id=>id && id!==current))return 'wait';"
            "if(!watch && !ids.includes(current) && document.querySelector('ytd-watch-flexy[video-id]'))return 'wait';"
            "const status=response?.playabilityStatus?.status;"
            "if(status==='LOGIN_REQUIRED')return reveal();"
            "if(protection?.protectedOnly(response,current))return 'protected';"
            "if(protection?.waitingForFormats(response,current))return 'wait';"
            "const v=p.querySelector('video.html5-main-video') || p.querySelector('video');"
            "const ad=p.matches('.ad-showing,.ad-interrupting');"
            "const paused=!ad && p.getPlayerState?.()===2;"
            // Prefer the embed even if the watch decoder is already playing.
            // Only a matching, explicit restriction can select the page here.
            "if(status==='OK' && details?.videoId===current && response.playabilityStatus.playableInEmbed===false){"
                "const page=window[Symbol.for('com.hhq365.tvbro.watchPage')];"
                "reveal();"
                "page?.begin(p,current,requested,resume,linkStart);"
                "return 'original';"
            "}"
            "if(details?.isLive || data?.isLive || (!ad && (v?.duration===Infinity || v?.ended)))return {seconds:0,paused,ignoreResume:true};"
            "const start=configuredStart(response);"
            "if(start)return {seconds:start,paused};"
            // Never copy a clock from an ad or a failed decoder. A matching
            // playbackStartConfig may still arrive during the next few polls.
            "const failed=v?.error || p.classList.contains('ytp-error');"
            // A matching VOD response still has a usable duration when the
            // hidden decoder fails or is seeking. Only trust a settled clock.
            "if(clockFloor && !ad && status==='OK' && details?.videoId===current && !details.isLiveContent){"
                "const duration=Number(details.lengthSeconds);"
                "if(Number.isSafeInteger(duration) && duration>0 && duration<=2147483647){"
                    "if(!v || failed || v.seeking)return {cardDuration:duration,paused};"
                    "const time=Math.floor(v.currentTime),clock=Math.floor(p.getCurrentTime?.());"
                    "if(v.readyState>=1 && time>=clockFloor && time<duration)return {seconds:time,paused};"
                    "return {cardDuration:duration,paused,clock:clock>=clockFloor && clock<duration?clock:0};"
                "}"
            "}"
            "if(ad || failed)return {seconds:0,atStart:true};"
            "if(!v || !(data?.video_id || details?.videoId) || v.seeking)return 'wait';"
            // A complete response can arrive well before the hidden decoder
            // gets metadata. Do not make the embed wait for a second stream.
            "if(v.readyState<1){"
                "if(start!==0 || status!=='OK' || data?.video_id!==current)return 'wait';"
                // A clock can point at a pending seek before it is reliable.
                "if(v.currentTime>=3 || p.getCurrentTime?.()>=3)return 'wait';"
                "return {seconds:0,zeroBeforeMetadata:true,paused};"
            "}"
            "const seconds=Number.isFinite(v.currentTime) ? Math.floor(v.currentTime) : 0;"
            // A short advance of the hidden player is not a resume point.
            // Explicit URL offsets and account-provided starts take precedence.
            "return {seconds:seconds<3?0:seconds,atStart:seconds<3,paused};"
        "};"
        "window[Symbol.for('com.hhq365.tvbro.watchCover')]=attached=>attached==='expired'?attempted&&expired:update(attached);"
        "addEventListener('popstate',()=>update());"
        "addEventListener('pageshow',()=>update());"
        "addEventListener('yt-navigate-finish',()=>update());"
        "update();"
    "})()";
}

// Each failure has its own identity, even if a later visit uses the same URL.
@interface BrowserPageRecovery : NSObject
@property (nonatomic, copy) NSURLRequest *request;
@property (nonatomic) BOOL retryRequest;
@property (nonatomic) BOOL waiting;
@end

@implementation BrowserPageRecovery
@end

// Unlike an individual retry, this deadline spans process losses, backoff
// and provisional loads until we have a usable replacement document.
@interface BrowserGridRecovery : NSObject
@property (nonatomic, copy) NSURLRequest *request;
@property (nonatomic) UIActivityIndicatorView *progress;
@property (nonatomic) BOOL fromTop;
@property (nonatomic) BOOL expired;
@property (nonatomic) BOOL issuingRetry;
@end

@implementation BrowserGridRecovery
@end

@interface BrowserPlayerExit : NSObject
@property (nonatomic) NSMutableArray<NSString *> *historySteps;
@end

@implementation BrowserPlayerExit
@end

// WKUserContentController retains its message handlers. Keep the tab weak.
@interface BrowserHistoryObserver : NSObject
@property (nonatomic, weak) BrowserWebView *page;
+ (id)scriptForPage:(BrowserWebView *)page;
@end

@interface BrowserWebView ()

@property (nullable, nonatomic, strong) id runtimeWebView;
@property (nonatomic) id contentController;
@property (nonatomic) BrowserHLSBridge *hlsBridge;
@property (nonatomic) id adRules;
@property (nonatomic) BOOL adRulesInstalled;
@property (nonatomic) NSNumber *youTubeAdBlocking; // nil for preview-only views
@property (nonatomic, readwrite) NSUInteger blockedAdCount;
@property (nonatomic) BOOL compilingRules;
@property (nonatomic) NSURLRequest *pendingRequest;
@property (nullable, nonatomic, strong) NSURLRequest *lastRequest;
@property (nullable, nonatomic, readwrite, copy) NSURLRequest *embedRequest;
@property (nullable, nonatomic, readwrite, copy) NSString *title;
@property (nonatomic, copy) NSString *userAgent;
@property (nonatomic) BOOL embeddedPlayback;
@property (nonatomic) BrowserWebView *youTubePreview;
@property (nonatomic) NSUInteger previewGeneration;
@property (nonatomic, copy) NSString *previewHref;
@property (nonatomic, copy) NSString *failedPreviewHref;
@property (nonatomic, weak) BrowserWebView *previewOwner;
@property (nonatomic) NSTimer *previewTimeout;
@property (nonatomic) double lastPreviewFrame;
@property (nonatomic) CGFloat unscaledOverflowWidth;
@property (nullable, nonatomic) NSURL *fittedPageURL;
@property (nullable, nonatomic, readwrite, copy) NSURL *pageURL;
@property (nonatomic) CFTimeInterval bilibiliWindowDeadline;
@property (nullable, nonatomic, copy) NSURL *selectedBilibiliVideo;
@property (nonatomic, readwrite, getter=isLoading) BOOL loading;
@property (nonatomic, weak) id activeNavigation;
@property (nonatomic, weak) id manualReloadNavigation;
@property (nonatomic, weak) id homeNavigation;
@property (nonatomic, weak) UIView *watchSnapshot;
@property (nonatomic) BrowserPageRecovery *pendingRecovery;
@property (nonatomic) BrowserGridRecovery *gridRecovery;
@property (nonatomic, copy) NSURL *lastRecoveryURL;
@property (nonatomic) NSTimeInterval lastRecoveryTime;
@property (nonatomic) NSUInteger recoveryAttempts;
@property (nonatomic) CFTimeInterval conserveGridUntil;
@property (nonatomic) NSObject *emptyPageCheck;
@property (nonatomic) NSObject *youTubePlayerCheck;
@property (nonatomic) id historyScript;
@property (nonatomic, weak) id historyEnd;
@property (nonatomic, weak) id reportedHistoryItem;
@property (nonatomic) BOOL pageBack;
@property (nonatomic) BOOL pageForward;
@property (nonatomic) BOOL previousWatchPage;
@property (nonatomic) BOOL nextWatchPage;
@property (nonatomic, copy) NSString *requestedYouTubeVideoID;
@property (nonatomic, copy) NSDictionary *requestedYouTubeCard;
@property (nonatomic) CFTimeInterval youTubePlaybackRequestDeadline;
@property (nonatomic, copy) NSString *pagePlayerVideoID;
@property (nonatomic) NSURLRequest *watchFallback;
@property (nonatomic) BrowserPlayerExit *pendingPlayerExit;
@property (nonatomic) CFTimeInterval playerExitPolicyDeadline;
@property (nonatomic, copy) NSString *protectedPlaybackProbe;
@property (nonatomic) NSObject *protectedPlaybackCheck;

- (instancetype)initForEmbeddedPlaybackWithUserAgent:(NSString *)userAgent preview:(BOOL)preview NS_DESIGNATED_INITIALIZER;
- (id)currentHistoryItem;
- (void)notifyPageHistory;

@end

@implementation BrowserHistoryObserver

+ (id)scriptForPage:(BrowserWebView *)page {
    Class scripts = NSClassFromString(kBrowserUserScriptClassName);
    SEL add = NSSelectorFromString(@"addScriptMessageHandler:contentWorld:name:");
    id world = BrowserObjectResultForGetter(NSClassFromString(@"WKContentWorld"), @"defaultClientWorld");
    id controller = page.contentController;
    if (!world || ![controller respondsToSelector:add] || ![controller respondsToSelector:NSSelectorFromString(@"addUserScript:")] ||
        ![scripts instancesRespondToSelector:@selector(initWithSource:injectionTime:forMainFrameOnly:inContentWorld:)]) return nil;

    // Same-URL changes can bypass all WebKit UI notifications. Observe them
    // in an isolated world and let cached pages finish restoring first.
    NSString *source = @"(()=>{"
        "const nav=window.navigation;let queued=false,pushed=false;"
        "function changed(event){"
            "if(event.navigationType==='push'||(event.type==='pageshow'&&!event.persisted&&"
                "performance.getEntriesByType('navigation')[0]?.type==='navigate'))pushed=true;"
            "if(queued)return;queued=true;"
            "setTimeout(()=>{"
                "queued=false;"
                "window.webkit.messageHandlers.tvBroHistory.postMessage({url:location.href,pushed,"
                    "back:!!nav?.canGoBack,forward:!!nav?.canGoForward});"
                "pushed=false;"
            "},0);"
        "}"
        "nav?.addEventListener('currententrychange',changed);"
        "addEventListener('popstate',changed);addEventListener('pageshow',changed);"
    "})()";
    id script = [(id<BrowserUserScriptInitializer>)[scripts alloc] initWithSource:source
        injectionTime:0 forMainFrameOnly:YES inContentWorld:world];
    if (!script) return nil;
    BrowserHistoryObserver *observer = [self new];
    observer.page = page;
    ((void (*)(id, SEL, id, id, id))objc_msgSend)(controller, add, observer, world, @"tvBroHistory");
    return script;
}

- (void)userContentController:(id)controller didReceiveScriptMessage:(id)message {
    BrowserWebView *page = self.page;
    if (!page || controller != page.contentController || [message valueForKey:@"webView"] != page.runtimeWebView ||
        ![[[message valueForKey:@"frameInfo"] valueForKey:@"mainFrame"] boolValue]) return;
    NSDictionary *state = [message valueForKey:@"body"];
    if (![state isKindOfClass:NSDictionary.class] || ![state[@"url"] isEqual:page.pageURL.absoluteString]) return;
    id item = page.currentHistoryItem;
    if ([state[@"pushed"] isEqual:@YES] || item == page.historyEnd) page.historyEnd = nil;
    page.reportedHistoryItem = item;
    page.pageBack = [state[@"back"] isEqual:@YES];
    page.pageForward = [state[@"forward"] isEqual:@YES] || page.historyEnd != nil;
    [page notifyPageHistory];
}

@end

@implementation BrowserWebView

- (instancetype)initWithFrame:(CGRect)frame {
    return [self initWithUserAgent:nil allowsInlineMediaPlayback:YES];
}

- (instancetype)initWithCoder:(NSCoder *)coder {
    self = [super initWithCoder:coder];
    if (self) {
        [self commonInitWithUserAgent:nil allowsInlineMediaPlayback:YES preview:NO];
    }
    return self;
}

- (instancetype)initWithUserAgent:(NSString *)userAgent allowsInlineMediaPlayback:(BOOL)allowsInlineMediaPlayback {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        [self commonInitWithUserAgent:userAgent allowsInlineMediaPlayback:allowsInlineMediaPlayback preview:NO];
    }
    return self;
}

- (instancetype)initForEmbeddedPlaybackWithUserAgent:(NSString *)userAgent {
    return [self initForEmbeddedPlaybackWithUserAgent:userAgent preview:NO];
}

- (instancetype)initForEmbeddedPlaybackWithUserAgent:(NSString *)userAgent preview:(BOOL)preview {
    self = [super initWithFrame:CGRectZero];
    if (self) {
        _embeddedPlayback = YES;
        [self commonInitWithUserAgent:userAgent allowsInlineMediaPlayback:YES preview:preview];
    }
    return self;
}

- (NSString *)youTubeAdSettingScript {
    return [NSString stringWithFormat:@"window[Symbol.for('com.hhq365.tvbro.youtubeAds')]?.setEnabled(%@)",
            self.youTubeAdBlocking.boolValue ? @"true" : @"false"];
}

- (void)installPlayerScriptsWithAdBlocking:(BOOL)enabled {
    self.youTubeAdBlocking = @(enabled);
    NSString *protection = BrowserScriptResource(@"BrowserYouTubeProtection");
    if (protection.length) BrowserInstallUserScript(self.contentController, protection, YES);
    NSString *ads = BrowserScriptResource(@"BrowserYouTubeAds");
    if (ads.length) {
        BrowserInstallUserScript(self.contentController, ads, YES);
        BrowserInstallUserScript(self.contentController, self.youTubeAdSettingScript, YES);
    }
    NSString *adapter = BrowserScriptResource(@"BrowserYouTubeMediaSource");
    NSString *vp9 = BrowserScriptResource(@"BrowserYouTubeVP9");
    if (adapter.length) {
        NSString *script = [NSString stringWithFormat:@"(()=>{const tvBroWatch=%@;\n%@\n%@\n})();",
                            self.embeddedPlayback ? @"false" : @"true", vp9 ?: @"", adapter];
        BrowserInstallUserScript(self.contentController, script, YES);
    }
    if (self.embeddedPlayback) {
        NSString *controls = BrowserScriptResource(@"BrowserYouTubeControls");
        if (controls.length) BrowserInstallUserScript(self.contentController, controls, YES);
    } else {
        if (self.historyScript) {
            ((void (*)(id, SEL, id))objc_msgSend)(self.contentController, NSSelectorFromString(@"addUserScript:"), self.historyScript);
        }
        BrowserInstallUserScript(self.contentController, BrowserYouTubeWatchCoverScript(), YES);
        for (NSString *name in @[@"BrowserYouTubeWatch", @"BrowserTextSize", @"BrowserYouTubeGrid", @"BrowserYouTubeThumbnails", @"BrowserYouTubePreview", @"BrowserBilibili"]) {
            NSString *script = BrowserScriptResource(name);
            if (script.length) BrowserInstallUserScript(self.contentController, script, YES);
        }
        // The official embedded player doesn't need to wrap page fetch/XHR.
        if (kBrowserYouTubeNativeExtractionEnabled) {
            BrowserInstallUserScript(self.contentController, BrowserYouTubeRequestCaptureScript(), NO);
        }
    }
}

- (void)commonInitWithUserAgent:(NSString *)userAgent allowsInlineMediaPlayback:(BOOL)allowsInlineMediaPlayback preview:(BOOL)preview {
    BrowserEnsureWebKitRuntimeLoaded();

    self.backgroundColor = UIColor.blackColor;
    self.userAgent = userAgent;
    _zoomPercent = 100;

    Class configurationClass = NSClassFromString(kBrowserWebViewConfigurationClassName);
    Class webViewClass = NSClassFromString(kBrowserWebViewClassName);
    if (configurationClass == Nil || webViewClass == Nil) {
        return;
    }

    id configuration = [configurationClass new];
    // Browsing tabs and playback share WebKit's default persistent store.
    if (preview) {
        // Never fall back to the tab's signed-in store, even on older WebKit.
        Class stores = NSClassFromString(kBrowserWebsiteDataStoreClassName);
        SEL temporary = NSSelectorFromString(@"nonPersistentDataStore");
        SEL setter = NSSelectorFromString(@"setWebsiteDataStore:");
        if (![stores respondsToSelector:temporary] || ![configuration respondsToSelector:setter]) return;
        id store = ((id (*)(id, SEL))objc_msgSend)(stores, temporary);
        if (!store) return;
        ((void (*)(id, SEL, id))objc_msgSend)(configuration, setter, store);
    }
    SEL allowsInlineMediaPlaybackSelector = NSSelectorFromString(@"setAllowsInlineMediaPlayback:");
    if (configuration != nil && [configuration respondsToSelector:allowsInlineMediaPlaybackSelector]) {
        ((void (*)(id, SEL, BOOL))objc_msgSend)(configuration, allowsInlineMediaPlaybackSelector, allowsInlineMediaPlayback);
    }
    BrowserConfigurePrivateMediaPreferences(configuration);
    self.contentController = BrowserContentController(configuration);
    if (!self.embeddedPlayback) self.historyScript = [BrowserHistoryObserver scriptForPage:self];
    if (!preview) [self installPlayerScriptsWithAdBlocking:BrowserYouTubeAdBlockingEnabled()];
    if (self.embeddedPlayback) {
        if (preview) {
            BrowserInstallUserScript(self.contentController,
                @"for(const event of ['loadstart','play','playing','volumechange'])"
                 "document.addEventListener(event,({target})=>{"
                    "if(target instanceof HTMLMediaElement && !target.muted)target.muted=true;"
                 "},true);", YES);
        } else {
            self.hlsBridge = [BrowserHLSBridge installOnContentController:self.contentController];
        }
        // The user's selection happened in a different web view.
        SEL policy = NSSelectorFromString(@"setMediaTypesRequiringUserActionForPlayback:");
        if ([configuration respondsToSelector:policy]) {
            ((void (*)(id, SEL, NSUInteger))objc_msgSend)(configuration, policy, 0);
        }
    }

    id webViewObject = [(id<BrowserWebViewInitializer>)[webViewClass alloc]
        initWithFrame:self.bounds configuration:configuration];
    if (webViewObject == nil) {
        return;
    }

    self.runtimeWebView = webViewObject;
    if (!self.embeddedPlayback) {
        _scrollHistory = [[BrowserScrollHistory alloc] initWithPage:self];
        [webViewObject addObserver:self forKeyPath:@"URL" options:0 context:&BrowserPageURLContext];
        [webViewObject addObserver:self forKeyPath:@"title" options:0 context:&BrowserPageTitleContext];
        for (NSString *key in @[@"canGoBack", @"canGoForward"]) {
            [webViewObject addObserver:self forKeyPath:key options:0 context:&BrowserPageHistoryContext];
        }
    }
    UIView *runtimeView = (UIView *)webViewObject;
    runtimeView.frame = self.bounds;
    runtimeView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    runtimeView.backgroundColor = UIColor.blackColor;

    SEL navigationDelegateSelector = NSSelectorFromString(@"setNavigationDelegate:");
    if ([webViewObject respondsToSelector:navigationDelegateSelector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(webViewObject, navigationDelegateSelector, self);
    }

    SEL UIDelegateSelector = NSSelectorFromString(@"setUIDelegate:");
    if ([webViewObject respondsToSelector:UIDelegateSelector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(webViewObject, UIDelegateSelector, self);
    }

    [self prepareContentFiltering];
    [self addSubview:runtimeView];
    [self setUserAgent:userAgent];
}

- (void)dealloc {
    [_hlsBridge invalidate];
    if (!_embeddedPlayback) {
        [_runtimeWebView removeObserver:self forKeyPath:@"URL" context:&BrowserPageURLContext];
        [_runtimeWebView removeObserver:self forKeyPath:@"title" context:&BrowserPageTitleContext];
        for (NSString *key in @[@"canGoBack", @"canGoForward"]) {
            [_runtimeWebView removeObserver:self forKeyPath:key context:&BrowserPageHistoryContext];
        }
    }
}

- (void)layoutSubviews {
    [super layoutSubviews];
    ((UIView *)self.runtimeWebView).frame = self.bounds;
    [self applyPageScalingIfNeeded];
}

- (void)setUserInteractionEnabled:(BOOL)userInteractionEnabled {
    [super setUserInteractionEnabled:userInteractionEnabled];

    UIView *runtimeView = (UIView *)self.runtimeWebView;
    runtimeView.userInteractionEnabled = userInteractionEnabled;

    UIScrollView *scrollView = [self scrollView];
    scrollView.userInteractionEnabled = userInteractionEnabled;
    // Keep the app's pan recognizer as the only scrolling path on grids.
    // A simultaneous WebKit pan could otherwise coast past the loaded rows.
    if (!self.embeddedPlayback && BrowserYouTubeIsGridURL(self.pageURL)) scrollView.scrollEnabled = NO;
}

- (UIScrollView *)scrollView {
    SEL selector = NSSelectorFromString(@"scrollView");
    if (self.runtimeWebView == nil || ![self.runtimeWebView respondsToSelector:selector]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector);
}

- (NSURL *)currentURL {
    SEL selector = NSSelectorFromString(@"URL");
    if (self.runtimeWebView == nil || ![self.runtimeWebView respondsToSelector:selector]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector);
}

- (NSURLRequest *)request {
    NSURL *currentURL = [self currentURL];
    if (currentURL != nil) {
        return [NSURLRequest requestWithURL:currentURL];
    }
    return self.lastRequest;
}

- (BOOL)canReloadYouTubeGrid {
    // request may synthesize a GET from the visible URL even after a POST.
    return BrowserYouTubeIsGridURL(self.pageURL) && [self.lastRequest.URL isEqual:self.pageURL] &&
        [self.lastRequest.HTTPMethod isEqual:@"GET"];
}

- (BOOL)conservingGridResources {
    return self.conserveGridUntil > CACurrentMediaTime() && BrowserYouTubeIsGridURL(self.pageURL);
}

- (void)limitGridImagesIfNeeded {
    if (!self.conservingGridResources) return;
    NSInteger milliseconds = (NSInteger)((self.conserveGridUntil - CACurrentMediaTime()) * 1000);
    NSString *script = [NSString stringWithFormat:
        @"window[Symbol.for('com.hhq365.tvbro.deferCovers')]?.(%ld)", (long)milliseconds];
    [self evaluateJavaScript:script completion:^(__unused id result) {}];
}

- (void)handleMemoryWarning {
    [self dismissWatchSnapshot];
    [self.scrollHistory releaseListCaches];
    if (BrowserYouTubeIsGridURL(self.pageURL ?: self.lastRequest.URL)) {
        self.conserveGridUntil = CACurrentMediaTime() + BrowserGridResourceCooldown;
        [self limitGridImagesIfNeeded];
    }
}

// The page can traverse same-origin entries omitted by the WebKit UI.
// WebKit also sees cross-origin visits that window.navigation cannot expose.
- (BOOL)canStepBack {
    return self.canGoBack || (self.pageURL && self.pageBack && self.reportedHistoryItem == self.currentHistoryItem);
}

- (BOOL)canStepForward {
    return self.canGoForward || (self.pageURL && self.pageForward && self.reportedHistoryItem == self.currentHistoryItem);
}

- (void)notifyPageHistory {
    if ([self.delegate respondsToSelector:@selector(webViewDidChangePageHistory:)]) {
        [self.delegate webViewDidChangePageHistory:self];
    }
}

- (BOOL)canGoBack {
    if (self.previousWatchPage && self.pageURL) return YES;
    SEL selector = NSSelectorFromString(@"canGoBack");
    return self.runtimeWebView != nil && [self.runtimeWebView respondsToSelector:selector] ? ((BOOL (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector) : NO;
}

- (BOOL)canGoForward {
    if (self.nextWatchPage && self.pageURL) return YES;
    SEL selector = NSSelectorFromString(@"canGoForward");
    return self.runtimeWebView != nil && [self.runtimeWebView respondsToSelector:selector] ? ((BOOL (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector) : NO;
}

+ (BOOL)adBlockingEnabledForURL:(NSURL *)url {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *host = BrowserAdFilterHost(url);
    NSNumber *setting = host ? [defaults dictionaryForKey:kBrowserAdFilterOverrides][host] : nil;
    return setting ? setting.boolValue : [defaults boolForKey:@"TVBlockAds"];
}

+ (void)setAdBlockingEnabled:(BOOL)enabled forURL:(NSURL *)url {
    NSString *host = BrowserAdFilterHost(url);
    if (!host) return;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSMutableDictionary *overrides = [[defaults dictionaryForKey:kBrowserAdFilterOverrides] mutableCopy] ?: [NSMutableDictionary dictionary];
    if (enabled == [defaults boolForKey:@"TVBlockAds"]) [overrides removeObjectForKey:host];
    else overrides[host] = @(enabled);
    [defaults setObject:overrides forKey:kBrowserAdFilterOverrides];
}

- (void)applyYouTubeAdSetting {
    if (self.youTubeAdBlocking && [self.currentURL.host isEqualToString:@"www.youtube.com"]) {
        [self evaluateJavaScript:self.youTubeAdSettingScript completion:^(__unused id result) {}];
    }
}

- (void)updateContentFiltering {
    [self.youTubePlayer updateContentFiltering];
    [self updateContentFilteringForURL:self.pendingRequest.URL ?: self.request.URL];
}

- (void)updateContentFilteringForURL:(NSURL *)url {
    BOOL blockYouTubeAds = self.youTubeAdBlocking && BrowserYouTubeAdBlockingEnabled();
    if (blockYouTubeAds != self.youTubeAdBlocking.boolValue) {
        // Reload reuses this controller. Replace our document-start scripts
        // for future pages, and also notify the already loaded document.
        SEL remove = NSSelectorFromString(@"removeAllUserScripts");
        if ([self.contentController respondsToSelector:remove]) {
            ((void (*)(id, SEL))objc_msgSend)(self.contentController, remove);
            [self installPlayerScriptsWithAdBlocking:blockYouTubeAds];
            [self applyYouTubeAdSetting];
        }
    }
    if (!self.adRules) return;
    BOOL enabled = [BrowserWebView adBlockingEnabledForURL:url];
    if (enabled == self.adRulesInstalled) return;
    SEL action = NSSelectorFromString(enabled ? @"addContentRuleList:" : @"removeContentRuleList:");
    ((void (*)(id, SEL, id))objc_msgSend)(self.contentController, action, self.adRules);
    self.adRulesInstalled = enabled;
    if (!enabled) self.blockedAdCount = 0;
}

- (void)setBlockedAdCount:(NSUInteger)count {
    if (_blockedAdCount == count) return;
    _blockedAdCount = count;
    if ([self.delegate respondsToSelector:@selector(webViewDidChangeBlockedAdCount:)]) {
        [self.delegate webViewDidChangeBlockedAdCount:self];
    }
}

// Count only loads WebKit blocked. A CSS rule can hide several elements without blocking a request.
- (void)_webView:(id)webView contentRuleListWithIdentifier:(NSString *)identifier
 performedAction:(id)action forURL:(NSURL *)url {
    if (webView != self.runtimeWebView || !self.adRulesInstalled || ![identifier isEqualToString:kBrowserAdRuleList]) return;
    SEL blocked = NSSelectorFromString(@"blockedLoad");
    if ([action respondsToSelector:blocked] && ((BOOL (*)(id, SEL))objc_msgSend)(action, blocked)) {
        self.blockedAdCount++;
    }
}

// Even a tab starting on an unfiltered site can navigate to a filtered one.
// Prepare the shared list once so changing hosts never requires a reload.
- (void)prepareContentFiltering {
    id controller = self.contentController;
    SEL add = NSSelectorFromString(@"addContentRuleList:");
    SEL remove = NSSelectorFromString(@"removeContentRuleList:");
    if (![controller respondsToSelector:add] || ![controller respondsToSelector:remove]) return;
    static id compiled;
    if (compiled) {
        self.adRules = compiled;
        [self updateContentFiltering];
        return;
    }

    Class storeClass = NSClassFromString(@"WKContentRuleListStore");
    SEL defaultStore = NSSelectorFromString(@"defaultStore");
    if (![storeClass respondsToSelector:defaultStore]) return;
    id store = ((id (*)(id, SEL))objc_msgSend)(storeClass, defaultStore);
    SEL compile = NSSelectorFromString(@"compileContentRuleListForIdentifier:encodedContentRuleList:completionHandler:");
    if (![store respondsToSelector:compile]) return;
    NSArray *domains = @[@"doubleclick.net", @"googlesyndication.com", @"googleadservices.com",
                         @"adnxs.com", @"adsystem.com", @"amazon-adsystem.com", @"adservice.google.com",
                         @"taboola.com", @"outbrain.com", @"adform.net", @"adsrvr.org"];
    NSMutableArray *rules = [NSMutableArray array];
    for (NSString *domain in domains) {
        NSString *host = [domain stringByReplacingOccurrencesOfString:@"." withString:@"\\."];
        NSString *pattern = [NSString stringWithFormat:@"^https?://([a-z0-9.-]+\\.)?%@/", host];
        [rules addObject:@{@"trigger": @{@"url-filter":pattern}, @"action":@{@"type":@"block"}}];
    }
    // Keep player API requests, media streams and thumbnails intact.
    NSString *youtube = @"^https?://([a-z0-9.-]+\\.)?youtube\\.com/";
    for (NSString *path in @[@"pagead/", @"api/stats/ads[?/]"]) {
        [rules addObject:@{@"trigger": @{@"url-filter": [youtube stringByAppendingString:path]},
                           @"action": @{@"type": @"block"}}];
    }
    [rules addObject:@{@"trigger": @{@"url-filter": youtube},
                       @"action": @{@"type": @"css-display-none",
                                    @"selector": @"ytd-ad-slot-renderer, ytm-ad-slot-renderer, ytd-display-ad-renderer, "
                                                 "ytd-in-feed-ad-layout-renderer, ytd-promoted-sparkles-web-renderer, "
                                                 "ytd-promoted-video-renderer, ytd-companion-slot-renderer, "
                                                 "#player-ads, ytd-action-companion-ad-renderer, "
                                                 "ytd-player-legacy-desktop-watch-ads-renderer, "
                                                 "ytd-compact-promoted-video-renderer, ytd-carousel-ad-renderer, "
                                                 "ytd-promoted-sparkles-text-search-renderer"}}];
    NSData *json = [NSJSONSerialization dataWithJSONObject:rules options:0 error:nil];
    NSString *source = [[NSString alloc] initWithData:json encoding:NSUTF8StringEncoding];
    self.compilingRules = YES;
    __weak typeof(self) weakSelf = self;
    ((void (*)(id, SEL, id, id, id))objc_msgSend)(store, compile, kBrowserAdRuleList, source, ^(id list, NSError *error) {
        if (list) compiled = list;
        else NSLog(@"WebKit content filtering unavailable: %@", error.localizedDescription);
        BrowserWebView *view = weakSelf;
        view.adRules = list;
        view.compilingRules = NO;
        if (list) [view updateContentFiltering];
        NSURLRequest *pending = view.pendingRequest;
        view.pendingRequest = nil;
        if (pending) [view loadRequest:pending];
    });
}

// Finish the seek on the old watch document while it is still reachable.
// Coalesce concurrent navigation requests. The overlay bounds the wait even
// if its WebKit process has already gone away.
- (void)preparePlayerExit:(void (^)(BOOL current))completion {
    self.pendingPlayerExit = nil;
    BrowserYouTubePlayerView *player = self.youTubePlayer;
    if (!player) {
        completion(YES);
        return;
    }
    NSURL *url = self.pageURL;
    BrowserPlayerExit *pending = self.pendingPlayerExit = [BrowserPlayerExit new];
    [player syncPositionToPageWithCompletion:^{
        BOOL current = self.pendingPlayerExit == pending;
        if (current) self.pendingPlayerExit = nil;
        completion(current && (self.pageURL == url || [self.pageURL isEqual:url]) &&
                   (!self.youTubePlayer || self.youTubePlayer == player));
    }];
}

- (void)afterPlayerExit:(dispatch_block_t)action {
    [self preparePlayerExit:^(BOOL current) {
        if (!current) return;
        // A click or app-issued load can also reach the main-frame policy
        // callback. Reuse this sample while WebKit dispatches that navigation.
        if (self.youTubePlayer) self.playerExitPolicyDeadline = CACurrentMediaTime() + 0.5;
        action();
    }];
}

- (void)loadRequest:(NSURLRequest *)request {
    [self afterPlayerExit:^{ [self loadAfterPlayerExit:request]; }];
}

- (id)loadAfterPlayerExit:(NSURLRequest *)request {
    if (request == nil || self.runtimeWebView == nil) return nil;
    [self dismissWatchSnapshot];
    if (!self.gridRecovery.issuingRetry) [self cancelGridRecovery];
    self.pendingRecovery = nil;
    if (self.embeddedPlayback) {
        self.userStartedEmbed = NO;
        self.embedRequest = request;
    }
    self.lastRequest = request;
    if (self.compilingRules) {
        self.pendingRequest = request;
        return nil;
    }
    [self updateContentFilteringForURL:request.URL];
    SEL selector = NSSelectorFromString(@"loadRequest:");
    if (![self.runtimeWebView respondsToSelector:selector]) return nil;
    return ((id (*)(id, SEL, id))objc_msgSend)(self.runtimeWebView, selector, request);
}

- (void)loadYouTubeHome:(NSURL *)url {
    NSMutableURLRequest *home = [NSMutableURLRequest requestWithURL:url];
    home.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    [self afterPlayerExit:^{
        // WebKit can publish the new URL and remove the embed synchronously
        // inside loadRequest:, well before Home paints its first frame.
        UIView *frame = [self.youTubePlayer watchPageSnapshot];
        id navigation = [self loadAfterPlayerExit:home];
        if (!frame || !navigation) return;
        frame.frame = self.bounds;
        frame.userInteractionEnabled = NO;
        frame.accessibilityElementsHidden = YES;
        [self addSubview:frame];
        self.watchSnapshot = frame;
        self.homeNavigation = navigation;
        // Never retain a tab or a full-screen texture just for the timeout.
        __weak typeof(self) weakSelf = self;
        __weak UIView *snapshot = frame;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            if (snapshot && weakSelf.watchSnapshot == snapshot) [weakSelf dismissWatchSnapshot];
        });
    }];
}

- (BOOL)dismissWatchSnapshot {
    UIView *frame = self.watchSnapshot;
    self.watchSnapshot = nil;
    self.homeNavigation = nil;
    [frame removeFromSuperview];
    return frame != nil;
}

// Document commit can precede the first visible Home content by hundreds
// of milliseconds. Check only this replacement document while it is covered.
- (void)revealYouTubeHome {
    __weak UIView *snapshot = self.watchSnapshot;
    if (!snapshot) return;
    __weak typeof(self) weakSelf = self;
    [self evaluateJavaScript:
        @"Array.from(document.querySelectorAll('ytd-browse[page-subtype=home]:not([hidden]),ytm-browse,[role=dialog]'))"
         ".some(el=>el.getClientRects().length>0)"
        completion:^(id ready) {
            UIView *frame = snapshot;
            if (!frame || weakSelf.watchSnapshot != frame) return;
            if ([ready isEqual:@YES]) {
                [weakSelf dismissWatchSnapshot];
            } else {
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 80 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                    if (snapshot && weakSelf.watchSnapshot == snapshot) [weakSelf revealYouTubeHome];
                });
            }
        }];
}

- (void)stopLoading {
    [self dismissWatchSnapshot];
    self.manualReloadNavigation = nil;
    [self cancelBilibiliSelection];
    // A normal Stop can still get a provisional cancellation that restores
    // the preceding page URL. A discarded grid must ignore that callback.
    if (self.gridRecovery) self.activeNavigation = nil;
    [self cancelGridRecovery];
    self.pendingRecovery = nil;
    if (self.scrollHistory.coveringGridRecovery || self.scrollHistory.awaitingListDocument) [self.scrollHistory cancelRestoration];
    [self.scrollHistory dismissListSnapshot];
    self.loading = NO;
    self.pendingRequest = nil;
    SEL stop = NSSelectorFromString(@"stopLoading");
    if ([self.runtimeWebView respondsToSelector:stop]) {
        ((void (*)(id, SEL))objc_msgSend)(self.runtimeWebView, stop);
    }
}

- (void)reload {
    [self reloadDocumentFromTop:NO];
}

- (void)reloadFromTop {
    if (self.embeddedPlayback) return;
    [self.scrollHistory cancelRestoration];
    [self.scrollHistory releaseListCaches];
    NSURL *url = self.pageURL;
    // Use a site's own feed action only on a known home page. A logo on
    // another page could navigate away from a search, channel or player.
    if ((!url.path.length || [url.path isEqual:@"/"]) &&
        (BrowserYouTubeIsGridURL(url) || BrowserBilibiliPage(url))) {
        __weak typeof(self) weakSelf = self;
        [self evaluateJavaScript:@"window[Symbol.for('com.hhq365.tvbro.refresh')]?.()"
            completion:^(id handled) {
                BrowserWebView *page = weakSelf;
                if (page.isLoading || ![page.pageURL isEqual:url]) return;
                if ([handled isEqual:@YES]) {
                    [page.scrollHistory resetGridLimit];
                } else {
                    [page reloadDocumentFromTop:YES];
                }
            }];
        return;
    }
    [self reloadDocumentFromTop:YES];
}

- (void)reloadDocumentFromTop:(BOOL)fromTop {
    [self afterPlayerExit:^{ [self reloadAfterPlayerExitFromTop:fromTop]; }];
}

- (void)reloadAfterPlayerExitFromTop:(BOOL)fromTop {
    [self dismissWatchSnapshot];
    if (!self.gridRecovery.issuingRetry) [self cancelGridRecovery];
    self.pendingRecovery = nil;
    [self cancelYouTubePlaybackRequest];
    // Before the first commit WKWebView can have no reloadable entry, or
    // still point at the list the user was leaving for a watch page.
    NSURLRequest *request = self.lastRequest;
    BOOL retryGET = !self.pageURL && !self.embeddedPlayback && BrowserCanRetryYouTubePage(request.URL, request);
    SEL selector = NSSelectorFromString(@"reload");
    if ((!retryGET || [self.currentURL isEqual:request.URL]) && [self.runtimeWebView respondsToSelector:selector]) {
        id navigation = ((id (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector);
        self.manualReloadNavigation = fromTop ? navigation : nil;
        if (navigation) return;
    }
    if (retryGET) [self loadRequest:request];
}

- (void)prepareHistoryNavigation {
    [self dismissWatchSnapshot];
    [self cancelGridRecovery];
    self.pendingRecovery = nil;
    [self cancelYouTubePlaybackRequest];
    [self.scrollHistory savePosition];
}

// Toolbar actions step through the page's history, including entries that
// WKWebView skips. A second press during an embed sync shares the clock read.
- (void)stepPageHistoryBackwards:(BOOL)backwards {
    NSString *script = backwards ? @"history.back()" : @"history.forward()";
    if (self.pendingPlayerExit.historySteps) {
        [self.pendingPlayerExit.historySteps addObject:script];
        return;
    }
    NSMutableArray<NSString *> *steps = [NSMutableArray arrayWithObject:script];
    [self afterPlayerExit:^{
        [self prepareHistoryNavigation];
        // Both APIs can omit a gestureless cross-origin visit. Remember the
        // endpoint until we return to it or start a new branch.
        if (backwards && self.canStepBack && !self.canStepForward) {
            self.historyEnd = self.currentHistoryItem;
        }
        for (NSString *step in steps) {
            [self evaluateJavaScript:step completion:^(__unused id result) {}];
        }
    }];
    // A synchronous exit has already run the steps and has no pending token.
    self.pendingPlayerExit.historySteps = steps;
}

- (void)goBack {
    [self stepPageHistoryBackwards:YES];
}

- (void)goForward {
    [self stepPageHistoryBackwards:NO];
}

// A long Menu press retains its native Back behavior outside watch-to-watch navigation.
- (void)goBackFromRemote {
    if (self.pageURL && self.previousWatchPage) {
        [self goBack];
        return;
    }
    [self afterPlayerExit:^{
        [self prepareHistoryNavigation];
        SEL selector = NSSelectorFromString(@"goBack");
        if ([self.runtimeWebView respondsToSelector:selector]) {
            ((id (*)(id, SEL))objc_msgSend)(self.runtimeWebView, selector);
        }
    }];
}

- (void)evaluateJavaScript:(NSString *)script completion:(void (^)(id))completion {
    SEL selector = NSSelectorFromString(@"evaluateJavaScript:completionHandler:");
    if (script.length == 0 || ![self.runtimeWebView respondsToSelector:selector]) {
        completion(nil);
        return;
    }
    ((void (*)(id, SEL, id, id))objc_msgSend)(self.runtimeWebView, selector, script, ^(id result, NSError *error) {
        completion(error ? nil : result);
    });
}

- (void)resolvePageIconURL:(void (^)(NSURL * _Nullable))completion {
    // link.href resolves relative paths against <base>. The conventional
    // fallback always belongs to the page origin, even with a CDN base.
    NSString *script = @"(()=>{"
        "if(!['http:','https:'].includes(location.protocol))return null;"
        "let icon=null,best=-1;"
        "for(const link of document.querySelectorAll('link[rel][href]')){"
            "const rel=link.rel.toLowerCase().split(/\\s+/);"
            "const standard=rel.includes('icon');"
            "if(!standard&&!rel.includes('apple-touch-icon')&&!rel.includes('apple-touch-icon-precomposed'))continue;"
            "if(!link.getAttribute('href').trim()||(link.media&&!matchMedia(link.media).matches))continue;"
            "const url=link.href;"
            "if(!/^https?:|^data:image\\//i.test(url)||url.length>131072)continue;"
            "const svg=link.type==='image/svg+xml'||/\\.svg($|[?#])/i.test(url);"
            "const size=parseInt(link.sizes.value)||0;"
            "const score=svg?0:standard?(size>=64?4:size>=32?3:1):2;"
            "if(score>best){best=score;icon=url;}"
        "}"
        "return icon||location.origin+'/favicon.ico';"
    "})()";
    [self evaluateJavaScript:script completion:^(id result) {
        NSURL *url = [result isKindOfClass:NSString.class] ? [NSURL URLWithString:result] : nil;
        completion(url.user || url.password ? nil : url);
    }];
}

- (NSString *)stringByEvaluatingJavaScriptFromString:(NSString *)script {
    __block id evaluationResult = nil;
    __block BOOL finished = NO;
    [self evaluateJavaScript:script completion:^(id result) {
        evaluationResult = result;
        finished = YES;
    }];
    BrowserPumpRunLoopUntil(&finished);
    return BrowserStringFromJavaScriptResult(evaluationResult);
}

- (void)setMediaPlaybackSuspended:(BOOL)suspended {
    if (suspended) {
        self.userStartedEmbed = NO;
        [self cancelYouTubePlaybackRequest];
    }
    SEL selector = NSSelectorFromString(@"setAllMediaPlaybackSuspended:completionHandler:");
    if ([self.runtimeWebView respondsToSelector:selector]) {
        ((void (*)(id, SEL, BOOL, id))objc_msgSend)(self.runtimeWebView, selector, suspended, nil);
    } else if (suspended) {
        [self pauseAllMediaPlayback];
    }
}

- (void)pauseAllMediaPlayback {
    [self dismissWatchSnapshot];
    // A parked or closed tab must not dispatch an outstanding remote click.
    self.pendingPlayerExit = nil;
    [self cancelBilibiliSelection];
    [self.scrollHistory dismissListSnapshot];
    self.userStartedEmbed = NO;
    [self cancelYouTubePlaybackRequest];
    [self.youTubePlayer suspend];
    [self cancelYouTubePreview];
    if (self.runtimeWebView == nil) {
        return;
    }

    // Prefer WebKit's internal media pause APIs when available.
    SEL pauseWithCompletionHandlerSelector = NSSelectorFromString(@"pauseAllMediaPlaybackWithCompletionHandler:");
    if ([self.runtimeWebView respondsToSelector:pauseWithCompletionHandlerSelector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(self.runtimeWebView, pauseWithCompletionHandlerSelector, nil);
    } else {
        SEL pauseSelector = NSSelectorFromString(@"pauseAllMediaPlayback:");
        if ([self.runtimeWebView respondsToSelector:pauseSelector]) {
            ((void (*)(id, SEL, id))objc_msgSend)(self.runtimeWebView, pauseSelector, nil);
        } else {
            SEL privatePauseSelector = NSSelectorFromString(@"_pauseAllMediaPlayback");
            if ([self.runtimeWebView respondsToSelector:privatePauseSelector]) {
                ((void (*)(id, SEL))objc_msgSend)(self.runtimeWebView, privatePauseSelector);
            }
        }
    }

    // JS fallback for page media elements and common iframe-based players.
    NSString *pauseScript =
        @"(function(){"
            "function safe(fn){ try { fn(); } catch (error) {} }"
            "safe(function(){ window[Symbol.for('com.hhq365.tvbro.watchPage')]?.suspend(); });"
            "var media = document.querySelectorAll('video,audio');"
            "for (var i = 0; i < media.length; i++) {"
                "var element = media[i];"
                "safe(function(){ element.pause(); });"
                "safe(function(){ element.autoplay = false; });"
                "safe(function(){ element.removeAttribute('autoplay'); });"
            "}"
            "var iframePlayers = document.querySelectorAll('iframe');"
            "for (var j = 0; j < iframePlayers.length; j++) {"
                "var frame = iframePlayers[j];"
                "var src = String(frame.src || '').toLowerCase();"
                "if (!src) { continue; }"
                "safe(function(){"
                    "if (src.indexOf('youtube.com') !== -1 || src.indexOf('youtube-nocookie.com') !== -1) {"
                        "frame.contentWindow.postMessage(JSON.stringify({event:'command',func:'pauseVideo',args:''}), '*');"
                    "}"
                "});"
                "safe(function(){"
                    "if (src.indexOf('vimeo.com') !== -1) {"
                        "frame.contentWindow.postMessage(JSON.stringify({method:'pause'}), '*');"
                    "}"
                "});"
            "}"
        "})();";
    // Player teardown can run on the main queue that delivers the reply.
    // Waiting for this fire-and-forget fallback can block page recovery.
    [self evaluateJavaScript:pauseScript completion:^(__unused id result) {}];
}

- (NSString *)runtimeMediaPreferenceReport {
    if (self.runtimeWebView == nil) {
        return @"Runtime web view unavailable.";
    }

    NSArray<NSDictionary<NSString *, NSString *> *> *objectSelectors = @[
        @{@"label": @"WKWebView", @"selector": @""},
        @{@"label": @"Configuration", @"selector": @"configuration"},
        @{@"label": @"Configuration._preferences", @"selector": @"configuration._preferences"},
        @{@"label": @"Configuration.preferences", @"selector": @"configuration.preferences"},
        @{@"label": @"Configuration.defaultWebpagePreferences", @"selector": @"configuration.defaultWebpagePreferences"},
        @{@"label": @"Configuration.websiteDataStore", @"selector": @"configuration.websiteDataStore"},
        @{@"label": @"WKWebView._configuration", @"selector": @"_configuration"},
        @{@"label": @"WKWebView._page", @"selector": @"_page"},
    ];

    NSMutableDictionary<NSValue *, NSString *> *seenObjects = [NSMutableDictionary dictionary];
    NSMutableString *report = [NSMutableString string];

    for (NSDictionary<NSString *, NSString *> *entry in objectSelectors) {
        NSString *label = entry[@"label"] ?: @"Object";
        NSString *selectorPath = entry[@"selector"] ?: @"";
        id currentObject = self.runtimeWebView;

        if (selectorPath.length > 0) {
            NSArray<NSString *> *components = [selectorPath componentsSeparatedByString:@"."];
            for (NSString *component in components) {
                currentObject = BrowserObjectResultForGetter(currentObject, component);
                if (currentObject == nil) {
                    break;
                }
            }
        }

        if (currentObject == nil) {
            [report appendFormat:@"[%@] unavailable\n\n", label];
            continue;
        }

        NSValue *objectKey = [NSValue valueWithNonretainedObject:currentObject];
        NSString *previousLabel = seenObjects[objectKey];
        if (previousLabel != nil) {
            [report appendFormat:@"[%@] same object as %@ (%@)\n\n", label, previousLabel, NSStringFromClass([currentObject class])];
            continue;
        }
        seenObjects[objectKey] = label;

        NSArray<NSString *> *selectorNames = BrowserFilteredSelectorNamesForClass([currentObject class]);
        NSMutableArray<NSString *> *booleanLines = [NSMutableArray array];
        for (NSString *selectorName in selectorNames) {
            NSString *getterName = nil;
            if ([selectorName hasPrefix:@"set"] && [selectorName hasSuffix:@":"]) {
                getterName = BrowserGetterNameFromSetterName(selectorName);
            } else {
                getterName = selectorName;
            }

            NSString *valueDescription = BrowserBooleanValueDescriptionForObjectAndSelector(currentObject, getterName);
            if (valueDescription != nil) {
                [booleanLines addObject:[NSString stringWithFormat:@"%@ = %@", getterName, valueDescription]];
            }
        }

        [report appendFormat:@"[%@] %@\n", label, NSStringFromClass([currentObject class])];
        if (booleanLines.count > 0) {
            [report appendString:@"Boolean getters:\n"];
            for (NSString *line in booleanLines) {
                [report appendFormat:@"- %@\n", line];
            }
        } else {
            [report appendString:@"Boolean getters:\n- none resolved\n"];
        }

        [report appendString:@"Matching selectors:\n"];
        if (selectorNames.count == 0) {
            [report appendString:@"- none\n\n"];
            continue;
        }

        for (NSString *selectorName in selectorNames) {
            [report appendFormat:@"- %@\n", selectorName];
        }

        if ([label isEqualToString:@"Configuration.preferences"]) {
            NSArray<NSDictionary<NSString *, NSString *> *> *featureEntries = BrowserFeatureEntriesForPreferences(currentObject);
            [report appendString:@"Feature entries:\n"];
            if (featureEntries.count == 0) {
                [report appendString:@"- none\n"];
            } else {
                for (NSDictionary<NSString *, NSString *> *featureEntry in featureEntries) {
                    NSString *featureSource = featureEntry[@"source"] ?: @"features";
                    NSString *featureName = featureEntry[@"name"] ?: @"Unknown";
                    NSString *featureEnabled = featureEntry[@"enabled"] ?: @"unknown";
                    NSString *featureKey = featureEntry[@"key"];
                    if (featureKey.length > 0) {
                        [report appendFormat:@"- [%@] %@ (%@) = %@\n", featureSource, featureName, featureKey, featureEnabled];
                    } else {
                        [report appendFormat:@"- [%@] %@ = %@\n", featureSource, featureName, featureEnabled];
                    }
                }
            }
        }
        [report appendString:@"\n"];
    }

    return BrowserPreviewString(report, 24000);
}

- (void)setUserAgent:(NSString *)userAgent {
    _userAgent = [userAgent copy];
    SEL selector = NSSelectorFromString(@"setCustomUserAgent:");
    if (self.runtimeWebView != nil && [self.runtimeWebView respondsToSelector:selector]) {
        ((void (*)(id, SEL, id))objc_msgSend)(self.runtimeWebView, selector, _userAgent);
    }
}

- (void)setScalesPageToFit:(BOOL)scalesPageToFit {
    _scalesPageToFit = scalesPageToFit;
    [self applyPageScalingIfNeeded];
}

- (void)setZoomPercent:(NSInteger)zoomPercent {
    zoomPercent = MIN(200, MAX(50, zoomPercent));
    if (self.embeddedPlayback || _zoomPercent == zoomPercent) return;
    _zoomPercent = zoomPercent;
    [self applyPageScalingIfNeeded];
    [self.scrollHistory resetGridLimit];
}

- (void)applyPageScalingIfNeeded {
    if (!self.runtimeWebView || self.embeddedPlayback) return;

    SEL getter = NSSelectorFromString(@"pageZoom");
    CGFloat current = [self.runtimeWebView respondsToSelector:getter] ?
        ((CGFloat (*)(id, SEL))objc_msgSend)(self.runtimeWebView, getter) : 1;
    CGFloat zoomValue = self.zoomPercent / 100.0;
    // Explicit zoom takes precedence. Once a wide page fits, WebKit reports
    // the viewport width, so keep the original width for subsequent layouts.
    if (self.scalesPageToFit && self.zoomPercent == 100) {
        UIScrollView *scrollView = self.scrollView;
        CGFloat contentWidth = scrollView.contentSize.width;
        CGFloat boundsWidth = CGRectGetWidth(scrollView.bounds);
        if (self.fittedPageURL != self.pageURL) {
            self.fittedPageURL = self.pageURL;
            self.unscaledOverflowWidth = 0;
        }
        if (!self.unscaledOverflowWidth && boundsWidth > 1 && contentWidth > boundsWidth + 1 && current > 0) {
            self.unscaledOverflowWidth = contentWidth / current;
        }
        if (boundsWidth > 1 && self.unscaledOverflowWidth > boundsWidth) {
            zoomValue = MAX(0.25, boundsWidth / self.unscaledOverflowWidth);
        }
    }

    SEL pageZoomSelector = NSSelectorFromString(@"setPageZoom:");
    if ([self.runtimeWebView respondsToSelector:pageZoomSelector]) {
        if ([self.runtimeWebView respondsToSelector:getter] && fabs(current - zoomValue) < 0.0001) return;
        ((void (*)(id, SEL, CGFloat))objc_msgSend)(self.runtimeWebView, pageZoomSelector, zoomValue);
        return;
    }

    // Older WebKit fallback. Scaling both the root and body squares the zoom.
    NSString *script = [NSString stringWithFormat:
        @"(()=>{const root=document.documentElement, key=Symbol.for('com.hhq365.tvbro.zoom'), z=%.4f;"
         "if (!root) return;"
         "if (z===1) { if (key in root) {root.style.zoom=root[key];delete root[key];} return; }"
         "if (!(key in root)) root[key]=root.style.zoom;"
         "if (root.style.zoom!==String(z)) root.style.zoom=String(z);})()", zoomValue];
    [self stringByEvaluatingJavaScriptFromString:script];
}

- (void)loadBilibiliSelection:(NSURLRequest *)request {
    BOOL video = BrowserBilibiliVideo(request.URL);
    // The desktop site redirects /video/BV… to /video/BV…/. WebKit starts
    // that redirect with default playback preferences. Use the final address
    // directly, preserving the part number, timestamp and fragment.
    if (video && [request.URL.host.lowercaseString isEqual:@"www.bilibili.com"] &&
        [request.URL.path hasPrefix:@"/video/BV"] && !request.URL.hasDirectoryPath) {
        NSURLComponents *parts = [NSURLComponents componentsWithURL:request.URL resolvingAgainstBaseURL:NO];
        parts.percentEncodedPath = [parts.percentEncodedPath stringByAppendingString:@"/"];
        NSMutableURLRequest *canonical = request.mutableCopy;
        canonical.URL = parts.URL;
        request = canonical;
    }
    self.selectedBilibiliVideo = video ? request.URL : nil;
    [self loadRequest:request];
}

- (void)cancelBilibiliSelection {
    self.bilibiliWindowDeadline = 0;
    self.selectedBilibiliVideo = nil;
}

- (BOOL)handleBilibiliSelection:(NSURL *)url {
    [self cancelBilibiliSelection];
    if (self.embeddedPlayback || !BrowserBilibiliPage(self.pageURL)) return NO;
    if (BrowserBilibiliSameTabTarget(url)) {
        [self loadBilibiliSelection:[NSURLRequest requestWithURL:url]];
        return YES;
    }
    // Some cards call window.open from a click handler without an anchor.
    if (!url) self.bilibiliWindowDeadline = CACurrentMediaTime() + 1;
    return NO;
}

- (void)updateTextFontSize:(NSUInteger)percent {
    if (self.embeddedPlayback) return;
    NSString *script = [NSString stringWithFormat:
        @"window[Symbol.for('com.hhq365.tvbro.textSize')]?.(%lu)", (unsigned long)percent];
    [self evaluateJavaScript:script completion:^(__unused id value) {}];
}

- (void)updateYouTubeColumns {
    if (self.embeddedPlayback || ![BrowserAdFilterHost(self.pageURL) isEqualToString:@"youtube.com"]) return;
    BOOL grid = BrowserYouTubeIsGridURL(self.pageURL);
    NSString *script = [NSString stringWithFormat:
        @"window[Symbol.for('com.hhq365.tvbro.grid')]?.configure(%d,%ld)",
        grid, (long)(grid ? BrowserYouTubeColumnCount() : 0)];
    [self evaluateJavaScript:script completion:^(__unused id value) {}];
    [self limitGridImagesIfNeeded];
    [self.scrollHistory resetGridLimit];
}

- (void)evaluateYouTubeHoverScript:(NSString *)script completion:(void (^)(BOOL))completion {
    NSUInteger generation = ++_previewGeneration;
    [self evaluateJavaScript:script completion:^(id result) {
        NSArray *hit = [result isKindOfClass:NSArray.class] && [result count] == 2 ? result : nil;
        if (generation == self.previewGeneration && BrowserYouTubeIsListURL(self.pageURL)) {
            NSString *href = [hit.lastObject isKindOfClass:NSString.class] ? hit.lastObject : nil;
            if (self.previewHref && ![self.previewHref isEqual:href]) [self cancelYouTubePreview];
            if (![self.failedPreviewHref isEqual:href]) self.failedPreviewHref = nil;
            if (href.length && !self.failedPreviewHref && !self.conservingGridResources) {
                self.previewHref = href;
                [self scheduleYouTubePreviewCheck];
            }
        }
        completion([hit.firstObject isKindOfClass:NSNumber.class] && [hit.firstObject boolValue]);
    }];
}

// Recheck the hit after the cursor settles. Lists can recycle a row or move
// its thumbnail without another remote event.
- (void)scheduleYouTubePreviewCheck {
    NSUInteger generation = self.previewGeneration;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 400 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
        typeof(self) self = weakSelf;
        if (!self || generation != self.previewGeneration) return;
        [self evaluateJavaScript:@"window[Symbol.for('com.hhq365.tvbro.preview')]?.()" completion:^(id result) {
            BrowserWebView *page = weakSelf;
            if (!page || generation != page.previewGeneration) return;
            NSDictionary *card = [result isKindOfClass:NSDictionary.class] ? result : nil;
            CGRect frame = BrowserYouTubePlayerFrame(card[@"frame"], CGRectGetWidth(page.bounds));
            if (![page.previewHref isEqual:card[@"href"]] || !CGRectContainsRect(page.bounds, frame) ||
                CGRectIsEmpty(frame) || !BrowserYouTubeIsListURL(page.pageURL)) {
                [page cancelYouTubePreview];
                return;
            }
            if (!page.youTubePreview) [page loadYouTubePreviewInFrame:frame];
            else page.youTubePreview.frame = frame;
            if (page.youTubePreview) [page checkPreviewPlayback];
        }];
    });
}

// Leave the original thumbnail in place until the embed can display a muted
// frame. A restricted or finished preview must never take over the watch page.
- (void)checkPreviewPlayback {
    NSUInteger generation = self.previewGeneration;
    __weak BrowserWebView *weakPreview = self.youTubePreview;
    NSString *state = @"(()=>{const v=document.querySelector('video');"
        "if(v?.error || document.querySelector('#movie_player.ytp-error'))return 'error';"
        "if(v?.ended)return 'ended';"
        "if(!v?.videoWidth || v.readyState<2 || v.paused || !v.muted)return 0;"
        "const q=v.getVideoPlaybackQuality?.();"
        "return q ? q.totalVideoFrames-q.droppedVideoFrames : v.webkitDecodedFrameCount??v.currentTime})()";
    [self.youTubePreview evaluateJavaScript:state completion:^(id status) {
        BrowserWebView *preview = weakPreview;
        BrowserWebView *page = preview.previewOwner;
        if (!page || generation != page.previewGeneration || page.youTubePreview != preview) return;
        if ([status isEqual:@"ended"]) {
            [page cancelYouTubePreview];
            return;
        }
        if ([status isEqual:@"error"] || (!status && preview.alpha > 0)) {
            [preview dismissFailedPreview];
            return;
        }
        if ([status isKindOfClass:NSNumber.class] && [status doubleValue] > 0 &&
            [status doubleValue] != preview.lastPreviewFrame) {
            preview.lastPreviewFrame = [status doubleValue];
            preview.alpha = 1;
            preview.previewTimeout.fireDate = [NSDate dateWithTimeIntervalSinceNow:6];
        }
        [page scheduleYouTubePreviewCheck];
    }];
}

- (void)loadYouTubePreviewInFrame:(CGRect)frame {
    NSURLRequest *request = BrowserYouTubePreviewRequest([NSURL URLWithString:self.previewHref], NSBundle.mainBundle.bundleIdentifier);
    if (!request) return;
    BrowserWebView *preview = [[self.class alloc] initForEmbeddedPlaybackWithUserAgent:self.userAgent preview:YES];
    if (!preview.runtimeWebView) return;
    preview.userInteractionEnabled = NO;
    preview.scrollView.scrollEnabled = NO;
    preview.scrollView.contentInsetAdjustmentBehavior = UIScrollViewContentInsetAdjustmentNever;
    preview.frame = frame;
    preview.alpha = 0;
    preview.clipsToBounds = YES;
    preview.layer.cornerRadius = 12;
    self.youTubePreview = preview;
    preview.previewOwner = self;
    // A hung web process may never answer the playback probe. Only actual
    // frames, not pointer movements over the same card, extend this timer.
    __weak BrowserWebView *weakPreview = preview;
    preview.previewTimeout = [NSTimer scheduledTimerWithTimeInterval:12 repeats:NO block:^(NSTimer *timer) {
        [weakPreview dismissFailedPreview];
    }];
    [self addSubview:preview];
    [preview loadRequest:request];
}

// A preview is disposable. Its navigation and process errors never enter
// the tab's recovery path or affect a newer preview on another card.
- (BOOL)dismissFailedPreview {
    BrowserWebView *page = self.previewOwner;
    if (!page || page.youTubePreview != self) return NO;
    NSString *href = page.previewHref;
    [page cancelYouTubePreview];
    page.failedPreviewHref = href;
    return YES;
}

- (void)cancelYouTubePreview {
    ++_previewGeneration;
    self.previewHref = nil;
    self.failedPreviewHref = nil;
    BrowserWebView *preview = self.youTubePreview;
    self.youTubePreview = nil;
    preview.previewOwner = nil;
    [preview.previewTimeout invalidate];
    preview.previewTimeout = nil;
    [preview setMediaPlaybackSuspended:YES];
    [preview stopLoading];
    [preview removeFromSuperview];
}

// Register before document start on YouTube, including a list that can
// become a watch page without a document navigation. Messages are accepted
// only from the current top-level watch URL, never from the list itself.
- (void)prepareWatchBridgeForURL:(NSURL *)url {
    if (self.embeddedPlayback) return;
    if (![url.host isEqual:@"www.youtube.com"] || !(BrowserYouTubeIsListURL(url) ||
        ([url.path isEqual:@"/watch"] && BrowserYouTubeVideoID(url, NULL)))) {
        [self.hlsBridge invalidate];
        self.hlsBridge = nil;
        return;
    }
    if (self.hlsBridge) return;
    self.hlsBridge = [BrowserHLSBridge installOnContentController:self.contentController];
    __weak typeof(self) owner = self;
    [self.hlsBridge bindWatchView:self.runtimeWebView onEvent:^(NSString *videoID, NSString *op, NSInteger seconds, BOOL paused) {
        BrowserWebView *page = owner;
        if (![page.pagePlayerVideoID isEqual:videoID] || page.youTubePlayer ||
            ![BrowserYouTubeVideoID(page.pageURL, NULL) isEqual:videoID]) return;
        if ([op isEqual:@"position"]) {
            page.youTubeResume = BrowserYouTubeResumeRecord(page.pageURL, seconds);
            if (paused && [page.delegate respondsToSelector:@selector(webViewDidSuspendYouTubePlayback:)])
                [page.delegate webViewDidSuspendYouTubePlayback:page];
            return;
        }
        BOOL play = !paused && [page canCheckYouTubePlayback];
        NSURLRequest *request = BrowserYouTubeEmbedRequest(page.pageURL, NSBundle.mainBundle.bundleIdentifier,
                                                           NO, seconds, play);
        if (!request) return;
        page.watchFallback = seconds ? BrowserYouTubeRequestAtPosition(request, seconds, play) : request;
        page.pagePlayerVideoID = nil;
        page.youTubeResume = nil;
        [page evaluateJavaScript:@"window[Symbol.for('com.hhq365.tvbro.watchCover')]?.('retry')" completion:^(id result) {
            if (page.watchFallback && [page.delegate respondsToSelector:@selector(webViewNeedsYouTubeFallback:)])
                [page.delegate webViewNeedsYouTubeFallback:page];
        }];
    }];
}

- (void)requestYouTubePlaybackForURL:(NSURL *)url {
    [self requestYouTubePlaybackForURL:url cardResume:nil];
}

- (void)requestYouTubePlaybackForURL:(NSURL *)url cardResume:(NSDictionary *)card {
    if (self.embeddedPlayback || ![url.path isEqualToString:@"/watch"]) return;
    self.youTubeResume = nil;
    NSInteger start = -1;
    self.requestedYouTubeVideoID = BrowserYouTubeParseVideo(url, -1, &start);
    self.requestedYouTubeCard = nil;
    if (start < 0 && [card isKindOfClass:NSDictionary.class] && [self.requestedYouTubeVideoID isEqual:card[@"video"]]) {
        NSNumber *seconds = card[@"seconds"], *percent = card[@"percent"];
        if ([seconds isKindOfClass:NSNumber.class] && seconds.integerValue > 0 && seconds.integerValue <= INT32_MAX)
            self.requestedYouTubeCard = @{@"seconds": @(seconds.integerValue)};
        else if ([percent isKindOfClass:NSNumber.class] && percent.integerValue > 0 && percent.integerValue < 100)
            self.requestedYouTubeCard = @{@"percent": @(percent.integerValue)};
    }
    self.youTubePlaybackRequestDeadline = CACurrentMediaTime() + 60;
}

- (void)cancelYouTubePlaybackRequest {
    self.requestedYouTubeVideoID = nil;
    self.requestedYouTubeCard = nil;
}

- (void)resolveYouTubePlayerForPage:(NSURL *)url completion:(void (^)(NSURLRequest *))completion {
    if (self.youTubePlayerCheck || self.embeddedPlayback || ![self.pageURL isEqual:url]) return;
    NSInteger explicitStart = -1;
    NSString *videoID = BrowserYouTubeParseVideo(url, -1, &explicitStart);
    if (!videoID) return;
    if ([self.watchFallback.URL.lastPathComponent isEqual:videoID]) {
        NSURLRequest *fallback = self.watchFallback;
        self.watchFallback = nil;
        completion(fallback);
        return;
    }
    if ([self.pagePlayerVideoID isEqual:videoID]) {
        completion(nil);
        return;
    }
    if (![url.path isEqualToString:@"/watch"]) {
        completion(BrowserYouTubePlayerRequest(url, NSBundle.mainBundle.bundleIdentifier));
        return;
    }
    // A newly playing video can advance a second or two before YouTube
    // restores the playhead. A negative retry count marks an explicit URL
    // time, distinct from having exhausted the clock checks during an ad.
    self.youTubePlayerCheck = [NSObject new];
    [self checkYouTubePlayer:videoID since:CACurrentMediaTime()
                 zeroRetries:explicitStart < 0 ? 6 : -1 confirmingZero:NO completion:completion];
}

- (void)checkYouTubeEmbedWithCompletion:(void (^)(BOOL, BOOL))completion {
    if (!self.embeddedPlayback) {
        completion(NO, NO);
        return;
    }
    // YouTube localizes the error text. Check its instruction to watch this
    // same video on YouTube, excluding sign-in prompts and configuration errors.
    NSString *script = @"(()=>{"
        "try{"
            "const vars=window.ytcfg?.get?.('PLAYER_VARS'),id=vars?.video_id;"
            "if(location.origin==='https://www.youtube.com' && /^[\\w-]{11}$/.test(id) && location.pathname==='/embed/'+id){"
                "const data=vars.embedded_player_response;"
                "const status=(typeof data==='string'?JSON.parse(data):data)?.previewPlayabilityStatus;"
                "if(status?.status==='LOGIN_REQUIRED')return 'ready';"
                "const model=status?.errorScreen?.playerInterstitialRenderer?.content?.interstitialViewModel;"
                "const link=model?.primaryButton?.buttonViewModel?.onTap?.innertubeCommand?.urlEndpoint?.url;"
                "if(status?.status==='UNPLAYABLE' && link){"
                    "const url=new URL(link,location.origin);"
                    "if(url.origin===location.origin && url.pathname==='/watch' && url.searchParams.get('v')===id)return 'restricted';"
                "}"
            "}"
        "}catch{}"
        // The embed may finish loading while the video is still on its
        // poster. Keep prompts, ads and manual playback accessible.
        "const root=document.querySelector('#movie_player'),"
            "v=root?.querySelector('video.html5-main-video')||root?.querySelector('video');"
        "if(!location.pathname.startsWith('/embed/') || new URL(location.href).searchParams.get('autoplay')!=='1')"
            "return document.querySelector('video,.ytp-large-play-button,.ytp-error') || document.body?.innerText.trim() ? 'ready' : 'wait';"
        "if(v?.error || root?.matches('.ad-showing,.ad-interrupting,.ytp-error') || "
            "document.querySelector('.ytp-error-content-wrap,.ytp-error,.ytm-player-error-message-renderer'))return 'ready';"
        "if([...document.querySelectorAll('[role=dialog]')].some(d=>d.getClientRects().length && "
            "getComputedStyle(d).visibility==='visible' && d.getAttribute('aria-hidden')!=='true'))return 'ready';"
        "const state=root?.getPlayerState?.();"
        "if(state===2 || state===5 || state===0)return 'ready';"
        "if(!v || window[Symbol.for('com.hhq365.tvbro.waitingForStart')]?.(v))return 'wait';"
        "const key=Symbol.for('com.hhq365.tvbro.startupClock');"
        "if(v.readyState<2 || !v.videoWidth || v.seeking || v.paused || v.ended){delete v[key];return 'wait';}"
        "if(state===1 || state==null)return 'ready';"
        // YouTube can still report buffering after a resume seek. A nonzero
        // timestamp alone may just be the requested start, not playback.
        "const prev=v[key],time=v.currentTime,src=v.currentSrc;"
        "v[key]={time,src};"
        "if(prev && prev.src===src && time>prev.time+0.01 && time-prev.time<1){delete v[key];return 'ready';}"
        "return 'wait';"
    "})()";
    [self evaluateJavaScript:script completion:^(id result) {
        completion([result isEqual:@"ready"], [result isEqual:@"restricted"]);
    }];
}

- (BOOL)restoreWatchPlayerForVideoID:(NSString *)videoID play:(BOOL)play {
    if (self.embeddedPlayback || ![BrowserYouTubeVideoID(self.pageURL, NULL) isEqual:videoID] ||
        [self.pagePlayerVideoID isEqual:videoID]) return NO;
    // Keep the original DOM, media position and history entry. Toolbar and
    // foreground changes can schedule another player check during this visit.
    self.youTubePlayerCheck = nil;
    self.pagePlayerVideoID = videoID;
    if (self.youTubePlayer && [self.delegate respondsToSelector:@selector(webViewWillRestoreYouTubePlayer:)]) {
        [self.delegate webViewWillRestoreYouTubePlayer:self];
    }
    [self.youTubePlayer removeFromSuperview];
    if (![self.pagePlayerVideoID isEqual:videoID]) return NO;
    NSString *script = [NSString stringWithFormat:
        @"window[Symbol.for('com.hhq365.tvbro.watchPlayer')]?.('%@',%@)",
        videoID, play && [self canCheckYouTubePlayback] ? @"'play'" : @"true"];
    [self evaluateJavaScript:script completion:^(__unused id result) {}];
    return YES;
}

- (void)restoreYouTubePageForVideoID:(NSString *)videoID {
    if (![self restoreWatchPlayerForVideoID:videoID play:NO]) return;
    if ([self.delegate respondsToSelector:@selector(webViewDidEncounterYouTubeEmbedRestriction:)]) {
        [self.delegate webViewDidEncounterYouTubeEmbedRestriction:self];
    }
}

- (void)tryProtectedYouTubePlayback:(NSString *)videoID requested:(BOOL)requested afterEmbed:(BOOL)afterEmbed {
    if (![self.pageURL.path isEqual:@"/watch"] ||
        ![self restoreWatchPlayerForVideoID:videoID play:requested && afterEmbed]) return;
    NSInteger linkStart = -1;
    BrowserYouTubeParseVideo(self.pageURL, -1, &linkStart);
    self.protectedPlaybackProbe = [NSString stringWithFormat:
        @"window[Symbol.for('com.hhq365.tvbro.protectedStatus')]?.('%@',%@,%ld)",
        videoID, requested ? @"true" : @"false", (long)linkStart];
    [self resumeProtectedYouTubeCheck];
}

- (BOOL)canCheckYouTubePlayback {
    return ![self.delegate respondsToSelector:@selector(webViewMayRecoverYouTubePage:)] ||
        [self.delegate webViewMayRecoverYouTubePage:self];
}

// Stop sampling as soon as the feature plays. A parked tab resumes its check
// when it becomes active, never presenting a prompt over another tab.
- (void)resumeProtectedYouTubeCheck {
    if (!self.protectedPlaybackProbe || self.protectedPlaybackCheck || ![self canCheckYouTubePlayback]) return;
    NSObject *check = [NSObject new];
    self.protectedPlaybackCheck = check;
    __weak typeof(self) weakSelf = self;
    [self evaluateJavaScript:self.protectedPlaybackProbe completion:^(id state) {
        typeof(self) page = weakSelf;
        if (page.protectedPlaybackCheck != check) return;
        if (![page canCheckYouTubePlayback]) {
            page.protectedPlaybackCheck = nil;
            return;
        }
        BOOL deferred = [state isEqual:@"failed"] &&
            [page.delegate respondsToSelector:@selector(webViewShowProtectedYouTubeFailure:)] &&
            ![page.delegate webViewShowProtectedYouTubeFailure:page];
        if (deferred || [state isEqual:@"wait"]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_main_queue(), ^{
                typeof(self) view = weakSelf;
                if (view.protectedPlaybackCheck != check) return;
                view.protectedPlaybackCheck = nil;
                [view resumeProtectedYouTubeCheck];
            });
            return;
        }
        page.protectedPlaybackCheck = nil;
        page.protectedPlaybackProbe = nil;
    }];
}

- (void)resetYouTubePagePlayer {
    self.pagePlayerVideoID = nil;
    self.watchFallback = nil;
    self.protectedPlaybackProbe = nil;
    self.protectedPlaybackCheck = nil;
}

- (void)checkYouTubePlayer:(NSString *)videoID since:(CFTimeInterval)started
               zeroRetries:(NSInteger)zeroRetries confirmingZero:(BOOL)confirmingZero
                completion:(void (^)(NSURLRequest *))completion {
    NSObject *check = self.youTubePlayerCheck;
    BOOL requested = [self.requestedYouTubeVideoID isEqual:videoID] &&
        CACurrentMediaTime() < self.youTubePlaybackRequestDeadline;
    BOOL selectedForPlay = requested && [self canCheckYouTubePlayback];
    NSInteger linkStart = -1;
    BrowserYouTubeParseVideo(self.pageURL, -1, &linkStart);
    NSInteger saved = selectedForPlay ? 0 : BrowserYouTubeResumeSeconds(self.youTubeResume, self.pageURL);
    NSDictionary *card = requested && linkStart < 0 ? self.requestedYouTubeCard : nil;
    // A hidden player may advance normally while we wait for a marked card.
    // Its first few seconds must not outrank the selected position.
    NSInteger clockFloor = card ? 3 + (NSInteger)(CACurrentMediaTime() - started) : 0;
    NSString *script = [NSString stringWithFormat:
        @"window[Symbol.for('com.hhq365.tvbro.watchPlayer')]?.('%@',false,%@,%ld,%ld,%ld)",
        videoID, selectedForPlay ? @"true" : @"false", (long)saved, (long)linkStart, (long)clockFloor];
    __weak typeof(self) weakSelf = self;
    [self evaluateJavaScript:script completion:^(id decision) {
        typeof(self) self = weakSelf;
        if (!self || self.youTubePlayerCheck != check) return;
        NSDictionary *state = [decision isKindOfClass:NSDictionary.class] ? decision : nil;
        CFTimeInterval elapsed = CACurrentMediaTime() - started;
        // Count time spent loading the watch page toward the grace period.
        // Check a newly arrived response again in case a resume seek follows.
        BOOL zeroBeforeMetadata = [state[@"zeroBeforeMetadata"] boolValue];
        BOOL confirmZero = zeroRetries >= 0 && zeroBeforeMetadata && (!confirmingZero || elapsed < 0.8);
        BOOL recheckStart = zeroRetries > 0 && [state[@"atStart"] boolValue];
        NSInteger duration = [state[@"cardDuration"] integerValue];
        NSInteger exact = [card[@"seconds"] integerValue];
        if (exact >= duration) exact = 0;
        // Keep the full grace period for an approximate or still missing clock.
        // A confirmed exact endpoint does not need to wait for hidden media.
        BOOL waitingForCard = card && !exact && (duration > 0 || zeroBeforeMetadata || [state[@"atStart"] boolValue]);
        if ((!decision || [decision isEqual:@"wait"] || recheckStart || confirmZero || waitingForCard) && elapsed < 3) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 200 * NSEC_PER_MSEC), dispatch_get_main_queue(), ^{
                if (self.youTubePlayerCheck != check) return;
                [self checkYouTubePlayer:videoID since:started
                             zeroRetries:recheckStart ? zeroRetries - 1 : zeroRetries
                          confirmingZero:zeroBeforeMetadata completion:completion];
            });
            return;
        }
        self.youTubePlayerCheck = nil;
        BOOL selected = [self.requestedYouTubeVideoID isEqual:videoID] &&
            CACurrentMediaTime() < self.youTubePlaybackRequestDeadline;
        BOOL sameCard = selected && card && self.requestedYouTubeCard == card;
        [self cancelYouTubePlaybackRequest];
        if ([decision isEqual:@"protected"]) {
            [self tryProtectedYouTubePlayback:videoID requested:selected afterEmbed:NO];
            completion(nil);
            return;
        }
        if ([decision isEqual:@"original"]) {
            self.pagePlayerVideoID = videoID;
            completion(nil);
            return;
        }
        if ([decision isEqual:@"page"]) {
            completion(nil);
            return;
        }
        if (selected || [state[@"ignoreResume"] boolValue]) self.youTubeResume = nil;
        NSInteger resume = BrowserYouTubeResumeSeconds(self.youTubeResume, self.pageURL);
        NSInteger seconds = [state[@"seconds"] integerValue];
        if (sameCard && duration > 0 && duration <= INT32_MAX && !seconds) {
            seconds = exact ?: [state[@"clock"] integerValue];
            // The bar is rounded. Rewind a few seconds so the viewer has context.
            if (!seconds) seconds = MAX(0, duration * [card[@"percent"] integerValue] / 100 - 5);
        }
        NSURLRequest *request = BrowserYouTubeEmbedRequest(self.pageURL, NSBundle.mainBundle.bundleIdentifier, NO,
            seconds, selected && ![state[@"paused"] boolValue]);
        completion(request && resume ? BrowserYouTubePausedRequest(request, resume) : request);
    }];
}

- (id)currentHistoryItem {
    id list = BrowserObjectResultForGetter(self.runtimeWebView, @"backForwardList");
    return BrowserObjectResultForGetter(list, @"currentItem");
}

- (void)updateHistoryItem {
    if (!self.scrollHistory) return;
    BOOL fromTop = self.manualReloadNavigation && self.manualReloadNavigation == self.activeNavigation;
    if (fromTop) self.manualReloadNavigation = nil;
    [self.scrollHistory didNavigateToItem:self.currentHistoryItem fromTop:fromTop];
}

- (void)publishTitle:(NSString *)title {
    if ([self.title isEqual:title]) return;
    self.title = title;
    if ([self.delegate respondsToSelector:@selector(webViewDidChangeTitle:)]) {
        [self.delegate webViewDidChangeTitle:self];
    }
}

- (void)refreshPageTitle {
    NSURL *page = self.pageURL;
    if (self.embeddedPlayback || !page || ![page isEqual:self.currentURL]) return;
    NSString *name = BrowserTabPageTitle([self.runtimeWebView valueForKey:@"title"], page);
    [self publishTitle:name.length ? name : page.host ?: @""];

    // The watch page can still say just "YouTube" after the video has loaded.
    // Its player and headings can also belong to the previous SPA navigation.
    if (name.length && [name caseInsensitiveCompare:@"YouTube"] != NSOrderedSame) return;
    NSString *videoID = BrowserYouTubeVideoID(page, NULL);
    if (!videoID) return;
    NSString *script = [NSString stringWithFormat:
        @"(()=>{const id='%@',p=document.getElementById('movie_player');"
         "const data=p?.getVideoData?.(),details=p?.getPlayerResponse?.()?.videoDetails;"
         "if(data?.video_id===id && data.title)return data.title;"
         "if(details?.videoId===id && details.title)return details.title;"
         "return document.querySelector('ytd-watch-flexy[video-id='+CSS.escape(id)+'] h1')?.textContent?.trim()})()", videoID];
    [self evaluateJavaScript:script completion:^(id result) {
        if (![result isKindOfClass:NSString.class] || ![result length] || ![page isEqual:self.pageURL]) return;
        if ([name isEqual:BrowserTabPageTitle([self.runtimeWebView valueForKey:@"title"], page)]) {
            [self publishTitle:result];
        }
    }];
}

- (void)publishPageURL {
    NSURL *url = self.currentURL;
    if (!url || [url isEqual:self.pageURL]) return;
    self.pendingPlayerExit = nil;
    self.playerExitPolicyDeadline = 0;
    [self prepareWatchBridgeForURL:url];
    NSString *previous = BrowserYouTubeVideoID(self.pageURL, NULL);
    if (!self.embeddedPlayback && previous && ![previous isEqual:BrowserYouTubeVideoID(url, NULL)]) {
        [self.hlsBridge reset];
        self.watchFallback = nil;
    }
    self.bilibiliWindowDeadline = 0;
    if (!BrowserYouTubeResumeSeconds(self.youTubeResume, url)) self.youTubeResume = nil;
    self.emptyPageCheck = nil;
    self.youTubePlayerCheck = nil;
    if (self.requestedYouTubeVideoID && ![self.requestedYouTubeVideoID isEqual:BrowserYouTubeVideoID(url, NULL)]) {
        [self cancelYouTubePlaybackRequest];
    }
    if (self.pagePlayerVideoID && ![self.pagePlayerVideoID isEqual:BrowserYouTubeVideoID(url, NULL)]) {
        [self resetYouTubePagePlayer];
    }
    [self cancelYouTubePreview];
    if (self.pageURL && !self.embeddedPlayback && [BrowserAdFilterHost(url) isEqualToString:@"youtube.com"]) {
        // Same-document history changes do not run document-start scripts.
        [self evaluateJavaScript:@"window[Symbol.for('com.hhq365.tvbro.watchCover')]?.()" completion:^(__unused id result) {}];
    }
    self.pageBack = self.pageForward = NO;
    self.previousWatchPage = self.nextWatchPage = NO;
    self.pageURL = url;
    if (!self.embeddedPlayback) {
        self.scrollView.scrollEnabled = self.userInteractionEnabled && !BrowserYouTubeIsGridURL(url);
    }
    [self refreshPageTitle];
    [self updateYouTubeColumns];
    if ([self.delegate respondsToSelector:@selector(webViewDidChangePageURL:)]) {
        [self.delegate webViewDidChangePageURL:self];
    }
}

- (void)recheckHistoryForSameDocumentNavigation:(BOOL)sameDocument {
    NSURL *url = self.pageURL;
    BOOL checkVideos = BrowserYouTubeIsListURL(url) || ([url.path isEqual:@"/watch"] && BrowserYouTubeVideoID(url, NULL));
    if (!sameDocument && !checkVideos) return;
    // On Back/Forward the URL may change before the web process switches
    // entries. Probe after the traversal, including full YouTube page loads.
    NSString *probe = checkVideos ? @"({href:location.href,...window[Symbol.for('com.hhq365.tvbro.watchHistory')]?.()})"
                                  : @"({href:location.href})";
    [self evaluateJavaScript:probe completion:^(id result) {
        if (self.isLoading || self.pageURL != url || ![result isKindOfClass:NSDictionary.class] ||
            ![result[@"href"] isEqual:url.absoluteString]) return;
        self.previousWatchPage = [result[@"back"] isEqual:@YES];
        self.nextWatchPage = [result[@"forward"] isEqual:@YES];
        [self notifyPageHistory];
        [self updateHistoryItem];
    }];
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object
                        change:(NSDictionary *)change context:(void *)context {
    if (context == &BrowserPageHistoryContext) {
        [self notifyPageHistory];
        return;
    }
    if (context == &BrowserPageTitleContext) {
        [self refreshPageTitle];
        return;
    }
    if (context != &BrowserPageURLContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }
    // pushState / replaceState don't get navigation delegate callbacks. For
    // full navigations wait for commit so a redirect cannot start a player.
    if (!self.isLoading && self.pageURL) {
        [self publishPageURL];
        [self updateHistoryItem];
        [self recheckHistoryForSameDocumentNavigation:YES];
    }
}

- (void)webView:(id)webView didStartProvisionalNavigation:(id)navigation {
    if (navigation != self.homeNavigation) [self dismissWatchSnapshot];
    if (navigation != self.manualReloadNavigation) self.manualReloadNavigation = nil;
    self.activeNavigation = navigation;
    self.pendingPlayerExit = nil;
    self.emptyPageCheck = nil;
    [self cancelYouTubePreview];
    [self.scrollHistory navigationStarted];
    self.youTubePlayerCheck = nil;
    [self resetYouTubePagePlayer];
    self.pendingRecovery = nil;
    self.loading = YES;
    self.pageURL = nil;
    [self cancelBilibiliSelection];
    self.title = nil;
    self.blockedAdCount = 0;
    if ([self.delegate respondsToSelector:@selector(webViewDidStartLoad:)]) {
        [self.delegate webViewDidStartLoad:self];
    }
}

- (void)webView:(id)webView didCommitNavigation:(id)navigation {
    if (navigation && navigation != self.activeNavigation) return;
    self.gridRecovery = nil;
    [self.hlsBridge reset];
    [self updateContentFilteringForURL:self.currentURL];
    // Back/Forward may restore a document created under the previous setting.
    [self applyYouTubeAdSetting];
    [self publishPageURL];
    [self updateHistoryItem];
    if (self.watchSnapshot) {
        if (navigation == self.homeNavigation && [self.pageURL.path isEqual:@"/"] && BrowserYouTubeIsListURL(self.pageURL)) {
            [self revealYouTubeHome];
        } else {
            [self dismissWatchSnapshot];
        }
    }
}

- (void)webView:(id)webView didFinishNavigation:(id)navigation {
    if (navigation && navigation != self.activeNavigation) return;
    self.gridRecovery = nil;
    self.activeNavigation = nil;
    self.pendingRecovery = nil;
    self.loading = NO;
    [self publishPageURL];
    [self refreshPageTitle];
    // Keep the method without retaining a submitted form body. Rebuilding
    // from the URL alone would make a POST eligible for automatic recovery.
    NSMutableURLRequest *committed = self.request.mutableCopy;
    if (self.lastRequest.HTTPMethod) committed.HTTPMethod = self.lastRequest.HTTPMethod;
    self.lastRequest = committed;
    // A finished grid can still be restoring its rows. Clear its failure
    // streak only if the replacement stays usable for a little while.
    if (self.recoveryAttempts && BrowserYouTubeIsGridURL(self.pageURL) &&
        [self.lastRecoveryURL isEqual:self.pageURL]) {
        NSTimeInterval retry = self.lastRecoveryTime;
        __weak typeof(self) weakSelf = self;
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
            BrowserWebView *page = weakSelf;
            if (page.lastRecoveryTime == retry && !page.loading && !page.waitingForListRecovery &&
                [page.lastRecoveryURL isEqual:page.pageURL]) {
                page.recoveryAttempts = 0;
            }
        });
    }
    [self applyPageScalingIfNeeded];
    // At commit a new document may not yet have a root to hold the style.
    [self updateYouTubeColumns];
    [self updateHistoryItem];
    [self recheckHistoryForSameDocumentNavigation:NO];
    if ([self.delegate respondsToSelector:@selector(webViewDidFinishLoad:)]) {
        [self.delegate webViewDidFinishLoad:self];
    }
}

- (void)webView:(id)webView didFailNavigation:(id)navigation withError:(NSError *)error {
    if (navigation && navigation != self.activeNavigation) return;
    if (navigation == self.homeNavigation) [self dismissWatchSnapshot];
    if ([self dismissFailedPreview]) return;
    if ([self deferFailedListRequest:error navigation:navigation]) return;
    [self cancelGridRecovery];
    [self.scrollHistory dismissListSnapshot];
    [self cancelYouTubePlaybackRequest];
    self.loading = NO;
    if ([self.delegate respondsToSelector:@selector(webView:didFailLoadWithError:)]) {
        [self.delegate webView:self didFailLoadWithError:error];
    }
}

- (void)webView:(id)webView didFailProvisionalNavigation:(id)navigation withError:(NSError *)error {
    if (navigation && navigation != self.activeNavigation) return;
    if (navigation == self.homeNavigation) [self dismissWatchSnapshot];
    self.manualReloadNavigation = nil;
    if ([self dismissFailedPreview]) return;
    if ([self deferFailedListRequest:error navigation:navigation]) return;
    [self cancelGridRecovery];
    [self.scrollHistory dismissListSnapshot];
    [self cancelYouTubePlaybackRequest];
    self.loading = NO;
    [self updateContentFilteringForURL:self.currentURL];
    if (!self.embeddedPlayback) [self publishPageURL];
    if ([self.delegate respondsToSelector:@selector(webView:didFailLoadWithError:)]) {
        [self.delegate webView:self didFailLoadWithError:error];
    }
}

- (void)webViewWebContentProcessDidTerminate:(id)webView {
    [self dismissWatchSnapshot];
    if ([self dismissFailedPreview]) return;
    self.activeNavigation = nil;
    self.emptyPageCheck = nil;
    [self.hlsBridge reset];
    self.youTubePlayerCheck = nil;
    [self resetYouTubePagePlayer];
    [self cancelYouTubePlaybackRequest];
    [self cancelYouTubePreview];
    NSURL *url = self.pageURL ?: self.lastRequest.URL;
    self.loading = NO;
    if (!self.embeddedPlayback) {
        if (!BrowserCanRetryYouTubePage(url, self.lastRequest)) {
            [self.scrollHistory cancelRestoration];
            return;
        }
        if (BrowserYouTubeIsListURL(url)) [self.scrollHistory preserveListPositionForRecoveryFromProcessLoss:YES];
        else [self.scrollHistory cancelRestoration];
        if (BrowserYouTubeIsGridURL(url)) {
            // Leave the recovery overlay intact. Avoid allocating more spare
            // frames and separate preview processes while the grid recovers.
            self.conserveGridUntil = CACurrentMediaTime() + BrowserGridResourceCooldown;
            NSLog(@"[TVBro] YouTube grid web content process terminated, recent retries: %lu",
                  (unsigned long)[self recentAttemptsForURL:url]);
        }
        // A pushState watch URL can differ from the last network request.
        if (![self.lastRequest.URL isEqual:url]) self.lastRequest = [NSURLRequest requestWithURL:url];
        [self prepareYouTubeRecoveryForRequest:self.lastRequest networkFailure:NO];
    }
    // Invalidate asynchronous player checks before any foreground callbacks.
    // Embedded players have their own retry policy and must keep their Referer.
    self.pageURL = nil;
    if ([self.delegate respondsToSelector:@selector(webViewDidLoseContentProcess:)]) {
        [self.delegate webViewDidLoseContentProcess:self];
    }
}

- (BOOL)waitingForListRecovery {
    // Once the retry starts, the saved row still belongs to the old document
    // until WebKit commits its replacement, even if the snapshot times out.
    if (self.loading && self.scrollHistory.awaitingListDocument) return YES;
    if (self.gridRecovery && !self.gridRecovery.fromTop) return YES;
    return self.pendingRecovery && BrowserYouTubeIsListURL(self.pendingRecovery.request.URL);
}

- (void)setGridRecovery:(BrowserGridRecovery *)grid {
    [_gridRecovery.progress removeFromSuperview];
    _gridRecovery = grid;
}

- (void)cancelGridRecovery {
    if (!self.gridRecovery) return;
    self.gridRecovery = nil;
    [self.scrollHistory cancelRestoration];
}

- (void)watchGridRecoveryForRequest:(NSURLRequest *)request fromTop:(BOOL)fromTop {
    if (self.gridRecovery || !BrowserYouTubeIsGridURL(request.URL) || ![request.HTTPMethod isEqual:@"GET"]) return;
    BrowserGridRecovery *grid = [BrowserGridRecovery new];
    grid.request = request;
    grid.fromTop = fromTop;
    self.gridRecovery = grid;
    __weak typeof(self) weakSelf = self;
    // Once the old frame expires, WebKit can still be waiting for the
    // document. Keep a lightweight loading view until commit or Stop,
    // including during the one retry from the top.
    NSTimeInterval delay = fromTop ? 0 : BrowserGridSnapshotLifetime;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        BrowserWebView *page = weakSelf;
        if (page.gridRecovery != grid || page.pageURL) return;
        UIActivityIndicatorView *progress = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleLarge];
        progress.userInteractionEnabled = NO;
        progress.backgroundColor = [UIColor colorWithWhite:0.12 alpha:1];
        progress.color = UIColor.whiteColor;
        progress.frame = page.bounds;
        progress.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        grid.progress = progress;
        [page addSubview:progress];
        [progress startAnimating];
    });
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        BrowserWebView *page = weakSelf;
        if (page.gridRecovery != grid) return;
        grid.expired = YES;
        [page recoverYouTubePageIfNeeded];
    });
}

- (void)finishStalledGridRecovery:(BrowserGridRecovery *)grid {
    if (self.pageURL || ![grid.request.URL isEqual:self.lastRequest.URL] ||
        ![self.lastRequest.HTTPMethod isEqual:@"GET"]) {
        [self cancelGridRecovery];
        return;
    }
    NSLog(@"[TVBro] YouTube grid document timeout, retry from top: %@", grid.fromTop ? @"exhausted" : @"starting");
    [self stopLoading];
    if (!grid.fromTop) {
        // A failed restore can repeatedly pull in the same long feed. Make
        // one clean GET without seeking through the old batches again.
        NSMutableURLRequest *request = grid.request.mutableCopy;
        request.cachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
        [self loadRequest:request];
        [self watchGridRecoveryForRequest:request fromTop:YES];
    } else if ([self.delegate respondsToSelector:@selector(webView:didFailLoadWithError:)]) {
        NSError *error = [NSError errorWithDomain:BrowserContentProcessErrorDomain code:2 userInfo:@{
            NSLocalizedDescriptionKey: @"The YouTube list is taking too long to load. Reload this page?"
        }];
        [self.delegate webView:self didFailLoadWithError:error];
    }
}

- (NSUInteger)recentAttemptsForURL:(NSURL *)url {
    if (![url isEqual:self.lastRecoveryURL] || NSProcessInfo.processInfo.systemUptime - self.lastRecoveryTime >= 60) return 0;
    return self.recoveryAttempts;
}

// Subresource and continuation requests belong to the live document. Only
// replay a failed main-frame GET with the original URL and headers.
- (BOOL)deferFailedListRequest:(NSError *)error navigation:(id)navigation {
    if (self.embeddedPlayback || self.gridRecovery.fromTop || !self.loading || ![error.domain isEqual:NSURLErrorDomain]) return NO;
    switch (error.code) {
        case NSURLErrorTimedOut:
        case NSURLErrorNetworkConnectionLost:
        case NSURLErrorNotConnectedToInternet:
        case NSURLErrorCannotFindHost:
        case NSURLErrorCannotConnectToHost:
        case NSURLErrorDNSLookupFailed:
            break;
        default:
            return NO;
    }
    NSURLRequest *request = self.lastRequest;
    NSURL *url = request.URL;
    NSURL *failed = error.userInfo[NSURLErrorFailingURLErrorKey];
    if (!failed && [error.userInfo[NSURLErrorFailingURLStringErrorKey] isKindOfClass:NSString.class]) {
        failed = [NSURL URLWithString:error.userInfo[NSURLErrorFailingURLStringErrorKey]];
    }
    if (![request.HTTPMethod isEqual:@"GET"] || !BrowserYouTubeIsListURL(url) ||
        ![url isEqual:failed] || (self.pageURL && ![url isEqual:self.pageURL])) return NO;
    // A stopped or superseded navigation can still fail after another visit
    // to exactly the same URL. It must not interrupt the newer load.
    if (navigation != self.activeNavigation) return YES;
    if (BrowserYouTubeIsGridURL(url)) NSLog(@"[TVBro] YouTube grid main request failed: %ld", (long)error.code);
    [self.scrollHistory preserveListPositionForRecovery];
    self.emptyPageCheck = nil;
    self.loading = NO;
    self.pageURL = nil;
    [self prepareYouTubeRecoveryForRequest:request networkFailure:YES];
    return YES;
}

- (void)prepareYouTubeRecoveryForRequest:(NSURLRequest *)request networkFailure:(BOOL)networkFailure {
    if (self.gridRecovery.fromTop) {
        // The clean load also lost its process. The owner will present the
        // reload action when this tab becomes active.
        self.gridRecovery.expired = YES;
        return;
    }
    [self watchGridRecoveryForRequest:request fromTop:NO];
    BrowserPageRecovery *recovery = [BrowserPageRecovery new];
    recovery.request = request;
    recovery.retryRequest = networkFailure;
    self.pendingRecovery = recovery;
    NSUInteger attempts = [self recentAttemptsForURL:request.URL];
    if (!BrowserYouTubeIsListURL(request.URL) || (!networkFailure && !attempts)) return;

    // A lost process must rebuild the document. Leave the first recovery
    // immediate, then back off instead of repeatedly restarting WebKit.
    NSUInteger step = networkFailure ? attempts : attempts - 1;
    // The grid's eight-second watchdog starts at the loss, not the retry.
    // Never let backoff consume the entire time available to restore a row.
    NSTimeInterval delay = BrowserYouTubeIsGridURL(request.URL) ? 1 : (step < 5 ? (1 << step) : 30);
    recovery.waiting = YES;
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, delay * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        BrowserWebView *page = weakSelf;
        if (page.pendingRecovery != recovery) return;
        recovery.waiting = NO;
        [page recoverYouTubePageIfNeeded];
    });
}

// A staged background tab can still have a window. Check the owner again
// when a delay expires and leave the request pending until the tab returns.
- (void)recoverYouTubePageIfNeeded {
    BrowserPageRecovery *recovery = self.pendingRecovery;
    if (!self.gridRecovery.expired && (!recovery || recovery.waiting)) return;
    if ([self.delegate respondsToSelector:@selector(webViewMayRecoverYouTubePage:)] &&
        ![self.delegate webViewMayRecoverYouTubePage:self]) return;
    if (self.gridRecovery.expired) {
        [self finishStalledGridRecovery:self.gridRecovery];
        return;
    }
    self.pendingRecovery = nil;
    NSURL *url = recovery.request.URL;
    if (self.loading || self.pageURL || ![url isEqual:self.lastRequest.URL] ||
        !BrowserCanRetryYouTubePage(url, self.lastRequest)) return;
    // An automatic reload can fall back to loadRequest: before the first
    // commit. Neither call should renew the original recovery deadline.
    BrowserGridRecovery *grid = self.gridRecovery;
    grid.issuingRetry = YES;
    [self retryYouTubePage:url failedRequest:recovery.retryRequest ? recovery.request : nil];
    grid.issuingRetry = NO;
}

// Some failed loads finish normally but leave an empty document. Check just
// once after startup, and confirm before acting. A missing JS reply, a slow
// load, a paused video or a sign-in prompt is not evidence of an empty page.
- (void)checkForEmptyYouTubePageWhileActive:(BOOL (^)(void))stillActive {
    if (self.emptyPageCheck || self.loading || self.embeddedPlayback ||
        !BrowserCanRetryYouTubePage(self.pageURL, self.lastRequest)) return;
    self.emptyPageCheck = [NSObject new];
    [self checkEmptyPage:self.emptyPageCheck whileActive:stillActive confirming:NO];
}

- (void)checkEmptyPage:(NSObject *)token whileActive:(BOOL (^)(void))stillActive confirming:(BOOL)confirming {
    __weak typeof(self) weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (confirming ? 2 : 12) * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        BrowserWebView *page = weakSelf;
        if (page.emptyPageCheck != token) return;
        if (!stillActive()) {
            page.emptyPageCheck = nil;
            return;
        }
        if (page.isLoading || page.youTubePlayer || page.scrollView.contentOffset.y > 0) return;
        [page evaluateJavaScript:
            @"document.readyState==='complete' && !!document.body && !document.hidden && "
             "!document.body.querySelector('video,audio,img,svg,canvas,iframe,button,input,a[href],[role=dialog],#movie_player') && "
             "!document.body.innerText.trim()"
            completion:^(id empty) {
                BrowserWebView *view = weakSelf;
                if (view.emptyPageCheck != token || ![empty isEqual:@YES] || !stillActive() ||
                    view.isLoading || view.youTubePlayer) return;
                if (confirming) [view retryYouTubePage:view.pageURL failedRequest:nil];
                else [view checkEmptyPage:token whileActive:stillActive confirming:YES];
            }];
    });
}

- (void)retryYouTubePage:(NSURL *)url failedRequest:(NSURLRequest *)request {
    NSUInteger attempts = [self recentAttemptsForURL:url];
    if (attempts && !BrowserYouTubeIsListURL(url)) {
        [self.scrollHistory dismissListSnapshot];
        if ([self.delegate respondsToSelector:@selector(webView:didFailLoadWithError:)]) {
            NSError *error = [NSError errorWithDomain:BrowserContentProcessErrorDomain code:1 userInfo:@{
                NSLocalizedDescriptionKey: @"YouTube stopped responding again. Reload this page?"
            }];
            [self.delegate webView:self didFailLoadWithError:error];
        }
        return;
    }
    self.lastRecoveryURL = url;
    self.lastRecoveryTime = NSProcessInfo.processInfo.systemUptime;
    self.recoveryAttempts = attempts + 1;
    if (request) [self loadRequest:request];
    else [self reload];
}

- (NSURLRequest *)requestFromNavigationAction:(id)navigationAction {
    if (navigationAction == nil) {
        return nil;
    }
    SEL requestSelector = NSSelectorFromString(@"request");
    if (![navigationAction respondsToSelector:requestSelector]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(navigationAction, requestSelector);
}

- (NSInteger)navigationTypeFromNavigationAction:(id)navigationAction {
    if (navigationAction == nil) {
        return 0;
    }
    SEL navigationTypeSelector = NSSelectorFromString(@"navigationType");
    if (![navigationAction respondsToSelector:navigationTypeSelector]) {
        return 0;
    }
    return ((NSInteger (*)(id, SEL))objc_msgSend)(navigationAction, navigationTypeSelector);
}

- (void)webView:(id)webView decidePolicyForNavigationResponse:(id)navigationResponse
        decisionHandler:(void (^)(NSInteger policy))decisionHandler {
    SEL responseSelector = NSSelectorFromString(@"response");
    SEL mainFrame = NSSelectorFromString(@"isForMainFrame");
    SEL canShow = NSSelectorFromString(@"canShowMIMEType");
    if ([navigationResponse respondsToSelector:responseSelector] &&
        [navigationResponse respondsToSelector:mainFrame] &&
        ((BOOL (*)(id, SEL))objc_msgSend)(navigationResponse, mainFrame)) {
        NSHTTPURLResponse *response = ((id (*)(id, SEL))objc_msgSend)(navigationResponse, responseSelector);
        BOOL unsupported = [navigationResponse respondsToSelector:canShow] &&
            !((BOOL (*)(id, SEL))objc_msgSend)(navigationResponse, canShow);
        if ([response isKindOfClass:NSHTTPURLResponse.class] && response.statusCode == 200 &&
            [@[@"http", @"https"] containsObject:response.URL.scheme.lowercaseString] &&
            ([response.URL isEqual:self.lastRequest.URL] && [self.lastRequest.HTTPMethod isEqual:@"GET"]) &&
            (unsupported || [[[response valueForHTTPHeaderField:@"Content-Disposition"] lowercaseString] hasPrefix:@"attachment"]) &&
            [self.delegate respondsToSelector:@selector(webView:offerDownload:)]) {
            decisionHandler(0);
            self.loading = NO;
            [self updateContentFilteringForURL:self.currentURL];
            [self.delegate webView:self offerDownload:response.URL];
            return;
        }
        // Server redirects can change the final host before document parsing.
        [self updateContentFilteringForURL:response.URL];
    }
    decisionHandler(1);
}

- (void)webView:(id)webView decidePolicyForNavigationAction:(id)navigationAction decisionHandler:(void (^)(NSInteger policy))decisionHandler {
    [self webView:webView decidePolicyForNavigationAction:navigationAction preferences:nil decisionHandler:^(NSInteger policy, id preferences) {
        if (decisionHandler) decisionHandler(policy);
    }];
}

- (void)webView:(id)webView decidePolicyForNavigationAction:(id)navigationAction
    preferences:(id)preferences decisionHandler:(void (^)(NSInteger policy, id preferences))decisionHandler {
    NSURLRequest *request = [self requestFromNavigationAction:navigationAction];
    NSInteger navigationType = [self navigationTypeFromNavigationAction:navigationAction];
    BOOL isMainFrameRequest = YES;

    SEL targetFrameSelector = NSSelectorFromString(@"targetFrame");
    if ([navigationAction respondsToSelector:targetFrameSelector]) {
        id targetFrame = ((id (*)(id, SEL))objc_msgSend)(navigationAction, targetFrameSelector);
        SEL mainFrameSelector = NSSelectorFromString(@"isMainFrame");
        if (!targetFrame && navigationType != 0 && [NSUserDefaults.standardUserDefaults boolForKey:@"TVBlockPopups"]) {
            decisionHandler(0, preferences);
            return;
        }
        if (!targetFrame) {
            isMainFrameRequest = NO; // New window, leave the originating tab alone.
        } else if ([targetFrame respondsToSelector:mainFrameSelector]) {
            isMainFrameRequest = ((BOOL (*)(id, SEL))objc_msgSend)(targetFrame, mainFrameSelector);
        }
    }

    NSURL *selection = isMainFrameRequest ? self.selectedBilibiliVideo : nil;
    if (selection) self.selectedBilibiliVideo = nil;
    BOOL shouldAllow = YES;
    if ([self.delegate respondsToSelector:@selector(webView:shouldStartLoadWithRequest:navigationType:)]) {
        shouldAllow = [self.delegate webView:self shouldStartLoadWithRequest:request navigationType:navigationType];
    }

    // WKNavigationTypeReload (3). A page reload loses the app Referer and
    // YouTube rejects the codec retry with player error 152-4.
    if (shouldAllow && isMainFrameRequest && self.embedRequest && navigationType == 3 &&
        [request.URL isEqual:self.currentURL]) {
        // Restored tabs start cued. A later Play on the remote authorizes
        // continuation only for this foreground embed and this codec retry.
        NSURLRequest *retry = BrowserYouTubeRetryRequest(self.embedRequest, request.URL);
        if (!retry) {
            NSURLRequest *playing = BrowserYouTubeRequestAtPosition(self.embedRequest, 0, YES);
            retry = BrowserYouTubeRetryRequest(playing, request.URL);
            // Pause or suspension may have won the race with location.reload().
            if (retry && !self.userStartedEmbed) retry = BrowserYouTubePausedRequest(retry, 0);
        }
        if (retry) {
            if (!self.window || UIApplication.sharedApplication.applicationState != UIApplicationStateActive)
                retry = BrowserYouTubePausedRequest(retry, 0);
            decisionHandler(0, preferences);
            [self loadRequest:retry];
            return;
        }
    }
    if (shouldAllow && isMainFrameRequest && request != nil) {
        if (self.gridRecovery && (![self.gridRecovery.request.URL isEqual:request.URL] ||
            ![request.HTTPMethod isEqual:@"GET"])) [self cancelGridRecovery];
        self.pendingRecovery = nil;
        // A real reload of the same scrolled list can also come from the
        // site. Ordinary continuation requests never enter this path.
        if (navigationType == 3 && !self.manualReloadNavigation && [self.pageURL isEqual:request.URL] &&
            BrowserYouTubeIsListURL(request.URL) && [request.HTTPMethod isEqual:@"GET"] &&
            self.scrollView.contentOffset.y > 0) {
            if (BrowserYouTubeIsGridURL(request.URL)) NSLog(@"[TVBro] YouTube grid same-page reload");
            // Home can reload from popstate. Keep the stalled-load watchdog
            // without forcing the old offset onto the page it just opened.
            if (!BrowserYouTubeIsHomeURL(request.URL)) [self.scrollHistory preserveListPositionForRecovery];
            [self watchGridRecoveryForRequest:request fromTop:NO];
        }
        [self.scrollHistory savePosition];
        self.lastRequest = request;
        [self prepareWatchBridgeForURL:request.URL];
        // Also covers link clicks and WebKit back/forward navigations.
        [self updateContentFilteringForURL:request.URL];
    } else if (!shouldAllow && isMainFrameRequest) {
        [self dismissWatchSnapshot];
        [self updateContentFilteringForURL:self.currentURL];
    }

    // A native loadRequest loses the remote's web gesture. Grant only the
    // selected document audible playback, leaving the player's mute state alone.
    if (shouldAllow && [selection isEqual:request.URL] && [request.HTTPMethod isEqual:@"GET"] &&
        (navigationType == -1 || navigationType == 0)) {
        SEL autoplay = NSSelectorFromString(@"_setAutoplayPolicy:");
        if ([preferences respondsToSelector:autoplay]) {
            ((void (*)(id, SEL, NSInteger))objc_msgSend)(preferences, autoplay, 1); // Allow
        }
    }
    // Site-issued top-level loads (including forms) can bypass loadRequest:.
    // Every policy decision, even a superseded one, must complete exactly once.
    if (shouldAllow && isMainFrameRequest && request.URL && self.youTubePlayer) {
        BOOL prepared = CACurrentMediaTime() < self.playerExitPolicyDeadline;
        self.playerExitPolicyDeadline = 0;
        if (!prepared) {
            [self preparePlayerExit:^(BOOL current) { decisionHandler(current ? 1 : 0, preferences); }];
            return;
        }
    }
    decisionHandler(shouldAllow ? 1 : 0, preferences);
}

- (id)webView:(id)webView
createWebViewWithConfiguration:(id)configuration
forNavigationAction:(id)navigationAction
windowFeatures:(id)windowFeatures {
    (void)webView;
    (void)configuration;
    (void)windowFeatures;

    NSURLRequest *request = [self requestFromNavigationAction:navigationAction];
    NSInteger navigationType = [self navigationTypeFromNavigationAction:navigationAction];

    // Consume at most one new window from this selection. Never promote an
    // iframe, form submission or blocked script popup to a top-level load.
    BOOL selected = self.bilibiliWindowDeadline > CACurrentMediaTime();
    self.bilibiliWindowDeadline = 0;
    if (selected && BrowserBilibiliPage(self.pageURL) && BrowserBilibiliSameTabTarget(request.URL) &&
        [request.HTTPMethod isEqual:@"GET"] && (navigationType == 0 ||
        (navigationType == -1 && ![NSUserDefaults.standardUserDefaults boolForKey:@"TVBlockPopups"]))) {
        id frame = BrowserObjectResultForGetter(navigationAction, @"sourceFrame");
        SEL mainFrame = NSSelectorFromString(@"isMainFrame");
        if ([frame respondsToSelector:mainFrame] && ((BOOL (*)(id, SEL))objc_msgSend)(frame, mainFrame)) {
            [self loadBilibiliSelection:request];
            return nil;
        }
    }

    BOOL delegateHandlesNewTabRequests = [self.delegate respondsToSelector:@selector(webView:shouldCreateNewTabWithRequest:navigationType:)];
    BOOL handledInTab = NO;
    if (delegateHandlesNewTabRequests) {
        handledInTab = [self.delegate webView:self shouldCreateNewTabWithRequest:request navigationType:navigationType];
    }

    if (!delegateHandlesNewTabRequests && !handledInTab && request != nil) {
        BOOL shouldAllow = YES;
        if ([self.delegate respondsToSelector:@selector(webView:shouldStartLoadWithRequest:navigationType:)]) {
            shouldAllow = [self.delegate webView:self shouldStartLoadWithRequest:request navigationType:navigationType];
        }
        if (shouldAllow) {
            [self loadRequest:request];
        }
    }

    return nil;
}

+ (id)defaultWebsiteDataStore {
    BrowserEnsureWebKitRuntimeLoaded();
    Class dataStoreClass = NSClassFromString(kBrowserWebsiteDataStoreClassName);
    SEL selector = NSSelectorFromString(@"defaultDataStore");
    if (dataStoreClass == Nil || ![dataStoreClass respondsToSelector:selector]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)((id)dataStoreClass, selector);
}

+ (id)defaultCookieStore {
    id dataStore = [self defaultWebsiteDataStore];
    SEL selector = NSSelectorFromString(@"httpCookieStore");
    if (dataStore == nil || ![dataStore respondsToSelector:selector]) {
        return nil;
    }
    return ((id (*)(id, SEL))objc_msgSend)(dataStore, selector);
}

+ (NSArray<NSHTTPCookie *> *)allCookies {
    id cookieStore = [self defaultCookieStore];
    SEL selector = NSSelectorFromString(@"getAllCookies:");
    if (cookieStore == nil || ![cookieStore respondsToSelector:selector]) {
        return NSHTTPCookieStorage.sharedHTTPCookieStorage.cookies ?: @[];
    }

    __block NSArray<NSHTTPCookie *> *cookies = nil;
    __block BOOL finished = NO;
    ((void (*)(id, SEL, id))objc_msgSend)(cookieStore, selector, ^(NSArray<NSHTTPCookie *> *fetchedCookies) {
        cookies = fetchedCookies;
        finished = YES;
    });
    BrowserPumpRunLoopUntil(&finished);
    return cookies ?: @[];
}

+ (NSSet<NSString *> *)allWebsiteDataTypes {
    Class dataStoreClass = NSClassFromString(kBrowserWebsiteDataStoreClassName);
    SEL selector = NSSelectorFromString(@"allWebsiteDataTypes");
    if (dataStoreClass == Nil || ![dataStoreClass respondsToSelector:selector]) {
        return [NSSet set];
    }
    return ((id (*)(id, SEL))objc_msgSend)((id)dataStoreClass, selector);
}

+ (void)removeWebsiteDataTypes:(NSSet<NSString *> *)websiteDataTypes completion:(void (^)(void))completion {
    id dataStore = [self defaultWebsiteDataStore];
    SEL selector = NSSelectorFromString(@"removeDataOfTypes:modifiedSince:completionHandler:");
    if (dataStore == nil || ![dataStore respondsToSelector:selector]) {
        if (completion != nil) {
            completion();
        }
        return;
    }

    NSDate *beginningOfTime = [NSDate dateWithTimeIntervalSince1970:0];
    ((void (*)(id, SEL, id, id, id))objc_msgSend)(dataStore, selector, websiteDataTypes, beginningOfTime, ^{
        if (completion != nil) {
            dispatch_async(dispatch_get_main_queue(), ^{
                completion();
            });
        }
    });
}

+ (void)clearCachedDataWithCompletion:(void (^)(void))completion {
    [[NSURLCache sharedURLCache] removeAllCachedResponses];

    NSMutableSet<NSString *> *websiteDataTypes = [[self allWebsiteDataTypes] mutableCopy];
    for (NSString *dataType in websiteDataTypes.allObjects) {
        if ([dataType.lowercaseString containsString:@"cookie"]) {
            [websiteDataTypes removeObject:dataType];
        }
    }

    [self removeWebsiteDataTypes:websiteDataTypes completion:completion];
}

+ (void)clearCookiesWithCompletion:(void (^)(void))completion {
    id cookieStore = [self defaultCookieStore];
    SEL getAllCookiesSelector = NSSelectorFromString(@"getAllCookies:");
    SEL deleteCookieSelector = NSSelectorFromString(@"deleteCookie:completionHandler:");
    if (cookieStore == nil || ![cookieStore respondsToSelector:getAllCookiesSelector] || ![cookieStore respondsToSelector:deleteCookieSelector]) {
        NSHTTPCookieStorage *storage = NSHTTPCookieStorage.sharedHTTPCookieStorage;
        for (NSHTTPCookie *cookie in storage.cookies) {
            [storage deleteCookie:cookie];
        }
        if (completion != nil) {
            completion();
        }
        return;
    }

    ((void (*)(id, SEL, id))objc_msgSend)(cookieStore, getAllCookiesSelector, ^(NSArray<NSHTTPCookie *> *cookies) {
        if (cookies.count == 0) {
            if (completion != nil) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    completion();
                });
            }
            return;
        }

        __block NSInteger remainingCount = cookies.count;
        for (NSHTTPCookie *cookie in cookies) {
            ((void (*)(id, SEL, id, id))objc_msgSend)(cookieStore, deleteCookieSelector, cookie, ^{
                remainingCount -= 1;
                if (remainingCount == 0 && completion != nil) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        completion();
                    });
                }
            });
        }
    });
}

+ (void)resetWebsiteDataWithCompletion:(void (^)(void))completion {
    [[NSURLCache sharedURLCache] removeAllCachedResponses];
    [self removeWebsiteDataTypes:[self allWebsiteDataTypes] completion:completion];
}

@end
