#import <XCTest/XCTest.h>

@interface BrowserRemoteTests : XCTestCase
@end

@implementation BrowserRemoteTests

- (void)press:(XCUIRemoteButton)button {
    [XCUIRemote.sharedRemote pressButton:button];
    [NSThread sleepForTimeInterval:0.35];
}

- (void)capture:(NSString *)name {
    XCUIScreenshot *shot = XCUIScreen.mainScreen.screenshot;
    XCTAttachment *attachment = [XCTAttachment attachmentWithScreenshot:shot];
    attachment.name = name;
    attachment.lifetime = XCTAttachmentLifetimeKeepAlways;
    [self addAttachment:attachment];
}

- (void)testToolbarAddressTabsAndSettings {
    self.continueAfterFailure = NO;
    XCUIApplication *app = [XCUIApplication new];
    app.launchArguments = @[@"-BrowserSession", @"{tabs=({URLString=\"about:blank\";});activeTabIndex=0;}",
                            @"-TVBarOrder", @"()", @"-TVBarInitialFocus", @"address", @"-TVBarHiddenActions", @"(history,find,settings)",
                            @"-DontShowDashboardOnLaunch", @"NO", @"-homepage", @"about:blank"];
    [app launch];
    XCUIElement *address = app.buttons[@"TVBar.address"];
    XCTAssertTrue([address waitForExistenceWithTimeout:5]);
    XCUIElementQuery *tabs = [app.buttons matchingIdentifier:@"TVBar.tab"];
    XCTAssertEqual(tabs.count, 1u);
    XCTAssertTrue(address.hasFocus);
    [self capture:@"toolbar"];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertFalse(address.exists);
    [self capture:@"home"];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue(address.hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCUIElement *field = app.textFields[@"Search or enter address"];
    XCTAssertTrue(field.hasFocus);
    [self capture:@"address"];
    [self press:XCUIRemoteButtonSelect];
    [self capture:@"keyboard"];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue(field.hasFocus);
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue(address.hasFocus);
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(tabs.firstMatch.hasFocus);
    [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.closeTab"].hasFocus);
    [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.newTab"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertEqual(tabs.count, 2u);
    XCTAssertTrue([tabs elementBoundByIndex:1].hasFocus);
    [self capture:@"tabs"];
    [self press:XCUIRemoteButtonMenu];
    [self press:XCUIRemoteButtonMenu];
    XCTAssertTrue(address.hasFocus);
    for (int i = 0; i < 5; i++) [self press:XCUIRemoteButtonRight];
    XCTAssertTrue(app.buttons[@"TVBar.more"].hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue(app.cells.firstMatch.hasFocus);
    [self capture:@"more"];
    for (int i = 0; i < 7; i++) [self press:XCUIRemoteButtonDown];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.staticTexts[@"Customize toolbar"] waitForExistenceWithTimeout:3]);
    [self capture:@"settings"];
    [self press:XCUIRemoteButtonDown];
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.staticTexts[@"Initial focus"] waitForExistenceWithTimeout:3]);
    [self capture:@"customize"];
    [self press:XCUIRemoteButtonMenu];
    [self capture:@"afterCustomize"];
    XCTAssertTrue([app.staticTexts[@"Search engine"] waitForExistenceWithTimeout:3]);
    XCTAssertTrue([app.cells elementBoundByIndex:1].hasFocus);
}

// A page-sized target detects a second Select leaking through the tab button.
// Keep the fixture offline so this test also exercises a fresh simulator.
- (void)testTabSelectionDoesNotClickThrough {
    self.continueAfterFailure = NO;
    NSString *html = @"<title>Pointer test</title><button style='position:fixed;inset:0' "
                      "onclick='this.innerText=\"Activated\"'>Ready</button>";
    NSString *base64 = [[html dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0];
    NSString *session = [NSString stringWithFormat:@"{tabs=({URLString=\"data:text/html;base64,%@\";});activeTabIndex=0;}", base64];
    XCUIApplication *app = [XCUIApplication new];
    app.launchArguments = @[@"-BrowserSession", session, @"-TVBarInitialFocus", @"address",
                            @"-DontShowDashboardOnLaunch", @"NO"];
    [app launch];
    XCUIElement *tab = app.buttons[@"TVBar.tab"];
    XCTAssertTrue([tab waitForExistenceWithTimeout:5]);
    XCTAssertTrue([app.buttons[@"Ready"] waitForExistenceWithTimeout:5]);
    [self press:XCUIRemoteButtonDown];
    XCTAssertTrue(tab.hasFocus);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertFalse(tab.exists);
    XCTAssertFalse([app.buttons[@"Activated"] waitForExistenceWithTimeout:1]);
    [self press:XCUIRemoteButtonSelect];
    XCTAssertTrue([app.buttons[@"Activated"] waitForExistenceWithTimeout:3]);
}

@end
