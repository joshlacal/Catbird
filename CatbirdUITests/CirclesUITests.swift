//
//  CirclesUITests.swift
//  CatbirdUITests
//
//  UI tests for Catbird Circles end-to-end user flows and rollout gates.
//

import XCTest

final class CirclesUITests: XCTestCase {
  private var app: XCUIApplication!

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  override func tearDownWithError() throws {
    app = nil
  }

  // MARK: - Launch Helpers

  private func launchWithCircles(extraArgs: [String] = []) {
    app = XCUIApplication()
    app.launchArguments = [
      "--e2e-mode",
      "--run-id=circles-ui-e2e",
      "--enable-circles",
      "--circles-server-capable",
      "--e2e-fixture-account"
    ] + extraArgs
    app.launch()
  }

  private func launchWithUnsupportedCircles() {
    app = XCUIApplication()
    app.launchArguments = [
      "--e2e-mode",
      "--run-id=circles-ui-unsupported",
      "--enable-circles",
      "--circles-unsupported-pds",
      "--e2e-fixture-account"
    ]
    app.launch()
  }

  // MARK: - Navigation & Action Helpers

  private func tapTab(_ name: String) {
    let tab = app.tabBars.buttons.matching(
      NSPredicate(format: "identifier == %@ OR label == %@", "tab_" + name.lowercased(), name)
    ).firstMatch
    XCTAssertTrue(tab.waitForExistence(timeout: 10), "Expected the \(name) tab")
    tab.tap()
  }

  private func switchAccount(to menuLabel: String) {
    // The toolbar avatar is a menu: a tap lists the signed-in accounts as `account.switch.<did>` rows.
    let accountMenu = app.buttons["toolbar.accountMenu"]
    XCTAssertTrue(accountMenu.waitForExistence(timeout: 5), "Expected the toolbar account menu")
    accountMenu.tap()
    let name = String(menuLabel.prefix { $0 != "," })
    let account = app.buttons.matching(
      NSPredicate(
        format: "(identifier BEGINSWITH %@ AND label BEGINSWITH %@) OR label == %@",
        "account.switch.", name, menuLabel)
    ).firstMatch
    XCTAssertTrue(account.waitForExistence(timeout: 5), "Expected the account menu to contain \(menuLabel)")
    account.tap()
  }

  private func openDrawer() {
    let feedSelector = app.buttons["Feed selector"]
    XCTAssertTrue(feedSelector.waitForExistence(timeout: 5), "Expected feed selector")
    feedSelector.tap()
  }

  private func openCirclesFeed() {
    if app.navigationBars["Circles"].exists {
      return
    }
    tapTab("Home")
    openDrawer()
    let circlesButton = app.buttons["Circles"]
    XCTAssertTrue(circlesButton.waitForExistence(timeout: 5), "Expected Circles feed entry in drawer or navigation")
    circlesButton.tap()
    XCTAssertTrue(app.navigationBars["Circles"].waitForExistence(timeout: 5), "Expected Circles navigation bar")
  }

  private func openCircleManagement() {
    let actions = app.navigationBars.buttons["Circle actions and settings"]
    XCTAssertTrue(actions.waitForExistence(timeout: 5), "Expected the actions menu in the Circle detail view")
    actions.tap()
    let settings = app.buttons["Circle Settings & Members"]
    XCTAssertTrue(settings.waitForExistence(timeout: 5), "Expected Circle management in the actions menu")
    settings.tap()
  }

  private func popToHome() {
    if app.navigationBars["Circles"].exists {
      let backButton = app.navigationBars["Circles"].buttons.firstMatch
      if backButton.exists {
        backButton.tap()
      }
    }
    tapTab("Home")
  }

  private func postContainer(for uri: String) -> XCUIElement {
    let el = app.otherElements["post.\(uri)"]
    XCTAssertTrue(el.waitForExistence(timeout: 5), "Expected post container for \(uri)")
    return el
  }

  /// Unsupported accounts should not advertise an unavailable preview feature.
  func testUnsupportedCapabilityHidesCircles() throws {
    launchWithUnsupportedCircles()
    openDrawer()
    XCTAssertFalse(app.buttons["Circles"].exists)
    XCTAssertFalse(app.buttons["Circles, unsupported"].exists)
    XCTAssertFalse(app.staticTexts["Circles requires a PDS that supports ATProto Spaces"].exists)
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "Unsupported account hides Circles"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  func testSupportedCapabilityShowsCircles() throws {
    launchWithCircles()
    openCirclesFeed()
    XCTAssertTrue(app.navigationBars["Circles"].waitForExistence(timeout: 5))
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = "Supported account shows Circles"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }

  /// 2. Approved end-to-end scenario: Create Circle, post, verify badge, remove member, verify removal disclosure
  func testCreatePostReplyLikeRemoveMember() throws {
    launchWithCircles()

    // 1. Open Circles feed and create "UI Family" circle
    openCirclesFeed()
    let createButton = app.buttons["Create Circle"]
    XCTAssertTrue(createButton.waitForExistence(timeout: 5), "Expected Create Circle button")
    createButton.tap()

    let nameField = app.textFields["Circle name"]
    XCTAssertTrue(nameField.waitForExistence(timeout: 5), "Expected Circle name text field")
    nameField.tap()
    nameField.typeText("UI Family")

    let submitCreate = app.navigationBars["New Circle"].buttons["Create Circle"]
    XCTAssertTrue(submitCreate.waitForExistence(timeout: 5), "Expected submit Create Circle button")
    submitCreate.tap()

    XCTAssertTrue(nameField.waitForNonExistence(timeout: 10), "Expected successful creation to dismiss the new Circle sheet")

    // Pop back to Home
    popToHome()
    let composeButton = app.buttons["compose.fab"]
    XCTAssertTrue(composeButton.waitForExistence(timeout: 5), "Expected compose FAB")
    composeButton.tap()
    let audiencePicker = app.buttons["composer.audiencePicker"]
    XCTAssertTrue(audiencePicker.waitForExistence(timeout: 5), "Expected audience picker in composer")
    XCTAssertTrue(audiencePicker.label.contains("Public"), "Default composer destination must be Public")

    audiencePicker.tap()
    let familyOption = app.buttons["UI Family"]
    XCTAssertTrue(familyOption.waitForExistence(timeout: 3), "Expected UI Family option in audience picker")
    familyOption.tap()
    XCTAssertTrue(audiencePicker.label.contains("UI Family"), "Audience should update to UI Family")

    // 3. Type post text and submit
    let editor = app.textViews.firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 5), "Expected post text editor")
    editor.tap()
    editor.typeText("private family update for all members")

    let postButton = app.buttons["Post"]
    XCTAssertTrue(postButton.waitForExistence(timeout: 5), "Expected Post button")
    postButton.tap()
    // 4. Open Circles feed and verify Circle badge and post container
    openCirclesFeed()
    let postText = app.staticTexts["private family update for all members"]
    XCTAssertTrue(postText.waitForExistence(timeout: 5), "Expected post text in Circles feed")
    let circleBadge = app.buttons.matching(identifier: "post.circleBadge")["Circle: UI Family"]
    XCTAssertTrue(circleBadge.waitForExistence(timeout: 5), "Expected UI Family circle badge on post")

    // 5. Verify reply and like actions inside this post container
    let targetContainer = app.otherElements.matching(NSPredicate(
      format: "identifier BEGINSWITH %@ AND identifier ENDSWITH %@",
      "post.at:space/did:plc:alicee2efixture/blue.catbird.circle/",
      "/did:plc:alicee2efixture/app.bsky.feed.post/e2e-post-1"
    )).containing(.staticText, identifier: "private family update for all members").firstMatch
    XCTAssertTrue(targetContainer.waitForExistence(timeout: 5))
    let createdPostIdentifier = targetContainer.identifier
    let replyButton = targetContainer.buttons["replyButton"].firstMatch
    XCTAssertTrue(replyButton.waitForExistence(timeout: 5), "Expected replyButton on Circle post")
    replyButton.tap()

    let replyAudiencePicker = app.buttons["composer.audiencePicker"]
    XCTAssertTrue(replyAudiencePicker.waitForExistence(timeout: 5), "Expected audience picker on reply")
    XCTAssertFalse(replyAudiencePicker.isEnabled, "Reply audience must be locked")
    XCTAssertTrue(replyAudiencePicker.label.contains("UI Family"), "Reply audience must be UI Family")

    let replyEditor = app.textViews.firstMatch
    XCTAssertTrue(replyEditor.waitForExistence(timeout: 5), "Expected reply text editor")
    replyEditor.tap()
    replyEditor.typeText("reply stays private")

    let replyPostButton = app.buttons["Post"]
    replyPostButton.tap()

    // Refresh Circles feed and check reply count
    openCirclesFeed()
    let updatedTarget = app.otherElements[createdPostIdentifier]
    let updatedReplyButton = updatedTarget.buttons["replyButton"].firstMatch
    XCTAssertTrue(updatedReplyButton.waitForExistence(timeout: 5), "Expected reply button on updated post")
    XCTAssertTrue(updatedReplyButton.label.contains("1"), "Reply count should be 1, got \(updatedReplyButton.label)")

    let likeButton = updatedTarget.buttons["likeButton"].firstMatch
    XCTAssertTrue(likeButton.waitForExistence(timeout: 5), "Expected likeButton on Circle post")
    likeButton.tap()
    let liked = NSPredicate(format: "label == %@", "Unlike, 1 like")
    let likedState = XCTNSPredicateExpectation(predicate: liked, object: likeButton)
    XCTAssertEqual(XCTWaiter.wait(for: [likedState], timeout: 5), .completed, "Expected the private post to show the unlike action and one like")

    // 6. Tapping the post opens its thread, where the reply can be read
    updatedTarget.staticTexts["private family update for all members"].firstMatch.tap()
    XCTAssertTrue(
      app.staticTexts["reply stays private"].firstMatch.waitForExistence(timeout: 10),
      "Expected the reply in the thread of the Circle post")

    // 7. Open Notifications, tap create-invite row, open settings, add & remove Bob
    tapTab("Notifications")
    let inviteRow = app.buttons["Alice invited you to UI Family"]
    XCTAssertTrue(inviteRow.waitForExistence(timeout: 5), "Expected create invite notification row")
    inviteRow.tap()

    openCircleManagement()

    let addMembers = app.buttons["Add Members"]
    XCTAssertTrue(addMembers.waitForExistence(timeout: 5))
    addMembers.tap()
    let search = app.searchFields.firstMatch
    XCTAssertTrue(search.waitForExistence(timeout: 5))
    search.tap()
    search.typeText("bob.test")
    let bob = app.buttons["Bob"]
    XCTAssertTrue(bob.waitForExistence(timeout: 5), "Expected Bob in member search results")
    bob.tap()
    XCTAssertTrue(bob.isSelected, "Tapping the member row must select Bob")
    // iOS hides the navigation toolbar while the native search field is active.
    app.buttons["Close"].tap()
    let finish = app.buttons["Finish selecting members"]
    XCTAssertTrue(finish.waitForExistence(timeout: 5))
    finish.tap()

    let bobHandle = app.staticTexts["@bob.test"]
    XCTAssertTrue(bobHandle.waitForExistence(timeout: 5), "Expected Bob’s handle in member list")

    let removeBobButton = app.buttons["Remove member Bob"]
    XCTAssertTrue(removeBobButton.waitForExistence(timeout: 5), "Expected Remove member button for Bob")
    removeBobButton.tap()

    let confirmRemove = app.buttons["Remove Member"]
    XCTAssertTrue(confirmRemove.waitForExistence(timeout: 5), "Expected Remove Member confirmation button")
    confirmRemove.tap()

    XCTAssertTrue(bobHandle.waitForNonExistence(timeout: 5), "Bob should no longer be present in member list")

    app.swipeUp()
    let removeDisclosure = app.otherElements["Circle privacy and membership disclosures"]
    XCTAssertTrue(removeDisclosure.waitForExistence(timeout: 5), "Expected removal disclosure in Circle settings")
    let removeDisclosureText = app.staticTexts["Removed members cannot access future posts, but prior downloads cannot be recalled."]
    XCTAssertTrue(removeDisclosureText.waitForExistence(timeout: 5), "Expected exact remove member disclosure copy")
  }

  /// 3. Destination lock during image upload: destination remains visible and non-interactive through upload
  func testDestinationLockedDuringImageUpload() throws {
    launchWithCircles(extraArgs: ["--e2e-auto-photo", "--e2e-slow-circle-upload"])

    let composeButton = app.buttons["compose.fab"]
    XCTAssertTrue(composeButton.waitForExistence(timeout: 5), "Expected compose FAB")
    composeButton.tap()

    let audiencePicker = app.buttons["composer.audiencePicker"]
    XCTAssertTrue(audiencePicker.waitForExistence(timeout: 5), "Audience picker must be present in composer")
    XCTAssertTrue(audiencePicker.label.contains("Public"), "Default composer destination must be Public")

    // Switch to Family destination
    audiencePicker.tap()
    let familyOption = app.buttons["Family"]
    XCTAssertTrue(familyOption.waitForExistence(timeout: 3), "Expected Family option in audience picker")
    familyOption.tap()
    XCTAssertTrue(audiencePicker.label.contains("Family"), "Audience should be Family")

    let editor = app.textViews.firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 5), "Expected text editor")
    editor.tap()
    editor.typeText("image destination lock")

    let mediaPreview = app.buttons["Remove Image"].firstMatch
    XCTAssertTrue(mediaPreview.waitForExistence(timeout: 5), "Expected deterministic image preview")

    let postButton = app.buttons["Post"]
    XCTAssertTrue(postButton.waitForExistence(timeout: 5), "Expected Post button")
    postButton.tap()

    // Observe the destination while the fixture upload is in flight.
    XCTAssertTrue(audiencePicker.exists, "Audience picker must remain visible during upload")
    XCTAssertTrue(audiencePicker.label.contains("Family"), "Audience picker must retain Family destination")
    XCTAssertFalse(audiencePicker.isEnabled, "Audience picker must be locked (disabled) during image upload")

    // Verify after post completes and feed displays rendered image
    XCTAssertTrue(audiencePicker.waitForNonExistence(timeout: 15), "Expected the successful post to dismiss the composer")
    XCTAssertTrue(app.buttons["compose.fab"].waitForExistence(timeout: 10), "Expected compose FAB after post submission")
    openCirclesFeed()
    let uploadedPost = app.staticTexts["image destination lock"]
    XCTAssertTrue(uploadedPost.waitForExistence(timeout: 10), "Expected posted image text to appear in Circles feed")

    let renderedImage = app.images["Circle image"]
    XCTAssertTrue(renderedImage.waitForExistence(timeout: 5), "Expected rendered Circle image in post")
  }

  func testUnqualifiedImagesKeepPrivateDraftUnsubmitted() throws {
    launchWithCircles(extraArgs: ["--e2e-auto-photo", "--circles-images-unavailable"])
    let compose = app.buttons["compose.fab"]
    XCTAssertTrue(compose.waitForExistence(timeout: 5))
    compose.tap()
    let audience = app.buttons["composer.audiencePicker"]
    XCTAssertTrue(audience.waitForExistence(timeout: 5))
    audience.tap()
    app.buttons["Family"].tap()
    XCTAssertTrue(app.staticTexts["Images are unavailable for this Circle. Remove the attachments to post text."].waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Post"].isEnabled)
    XCTAssertTrue(audience.label.contains("Family"))
    let capture = XCTAttachment(screenshot: app.screenshot())
    capture.name = "Circle-image-capability-gate-presentation-fixture"
    capture.lifetime = .keepAlways
    add(capture)
  }

  /// 4. Feed: Circle badge visible; no repost/quote/share actions. Baseline: public post has them.
  func testRedistributionControlsAbsentForCircleAndPresentForPublic() throws {
    launchWithCircles()

    openCirclesFeed()

    // First prove a Circle post and badge exists
    let postTarget = postContainer(for: "at:space/did:plc:alicee2efixture/blue.catbird.circle/family123/did:plc:alicee2efixture/app.bsky.feed.post/post1")

    let circlePostText = postTarget.staticTexts["Welcome to Family Circle"]
    XCTAssertTrue(circlePostText.waitForExistence(timeout: 5), "Seeded Family post text must exist")

    // The badge is a button that opens the Circle; its accessibility label names the Circle.
    let circleBadge = postTarget.buttons.matching(
      NSPredicate(format: "identifier == %@ AND label == %@", "post.circleBadge", "Circle: Family")
    ).firstMatch
    XCTAssertTrue(circleBadge.waitForExistence(timeout: 5), "Circle post with Family badge must exist")

    // For this Circle post container, repost and share buttons must NOT exist
    let circleRepostButton = postTarget.buttons["repostButton"]
    let circleShareButton = postTarget.buttons["shareButton"]

    XCTAssertFalse(circleRepostButton.exists, "Repost action must be absent for Circle posts")
    XCTAssertFalse(circleShareButton.exists, "Public share action must be absent for Circle posts")

    // Verify reply and like remain present for Circle post
    let replyButton = postTarget.buttons["replyButton"]
    let likeButton = postTarget.buttons["likeButton"]
    XCTAssertTrue(replyButton.waitForExistence(timeout: 5), "Reply button must remain available for Circle post")
    XCTAssertTrue(likeButton.waitForExistence(timeout: 5), "Like button must remain available for Circle post")

    let privateRow = XCTAttachment(screenshot: postTarget.screenshot())
    privateRow.name = "Private Circle post with reply and like controls"
    privateRow.lifetime = .keepAlways
    add(privateRow)

    // Pop back to Home
    popToHome()
    let publicTarget = postContainer(for: "at://did:plc:alicee2efixture/app.bsky.feed.post/publicpost1")

    let publicPostText = publicTarget.staticTexts["Hello public world from Alice"]
    XCTAssertTrue(publicPostText.waitForExistence(timeout: 5), "Public post text must exist")

    // Public posts have repost and share actions
    let publicRepostButton = publicTarget.buttons["repostButton"].firstMatch
    let publicShareButton = publicTarget.buttons["shareButton"].firstMatch
    XCTAssertTrue(publicRepostButton.waitForExistence(timeout: 5), "Public post must display repostButton")
    XCTAssertTrue(publicShareButton.waitForExistence(timeout: 5), "Public post must display shareButton")
    XCTAssertEqual(publicRepostButton.label, "Repost or Quote Post, 0 reposts")
    XCTAssertEqual(publicShareButton.label, "Share post")
    let publicRow = XCTAttachment(screenshot: publicTarget.screenshot())
    publicRow.name = "Public post with repost and share controls"
    publicRow.lifetime = .keepAlways
    add(publicRow)
  }

  /// 5. Thread: private reply remains locked in Family Circle.
  func testPrivateReplyRemainsInCircle() throws {
    launchWithCircles()

    openCirclesFeed()

    let target = postContainer(for: "at:space/did:plc:alicee2efixture/blue.catbird.circle/family123/did:plc:alicee2efixture/app.bsky.feed.post/post1")

    let replyButton = target.buttons["replyButton"].firstMatch
    XCTAssertTrue(replyButton.waitForExistence(timeout: 5), "Expected replyButton on Circle post")
    replyButton.tap()

    let audiencePicker = app.buttons["composer.audiencePicker"]
    XCTAssertTrue(audiencePicker.waitForExistence(timeout: 5), "Expected audience picker on reply composer")
    XCTAssertFalse(audiencePicker.isEnabled, "Reply audience must be locked to the parent Circle")
    XCTAssertTrue(audiencePicker.label.contains("Family"), "Reply audience must be Family")

    let editor = app.textViews.firstMatch
    XCTAssertTrue(editor.waitForExistence(timeout: 5), "Expected text editor")
    editor.tap()
    editor.typeText("locked circle reply")

    let postButton = app.buttons["Post"]
    postButton.tap()

    let updatedTarget = postContainer(for: "at:space/did:plc:alicee2efixture/blue.catbird.circle/family123/did:plc:alicee2efixture/app.bsky.feed.post/post1")
    let updatedReply = updatedTarget.buttons["replyButton"].firstMatch
    XCTAssertTrue(updatedReply.waitForExistence(timeout: 5), "Expected reply button")
    XCTAssertTrue(updatedReply.label.contains("1"), "Parent post reply count should be 1")
  }

  /// 6. Notifications: generic push causes authenticated Circle refresh.
  func testGenericNotificationRefresh() throws {
    launchWithCircles()

    tapTab("Notifications")
    let initialNotif = app.buttons["circle.notification.notif-1"]
    XCTAssertTrue(initialNotif.waitForExistence(timeout: 10), "Expected initial seeded Circle notification row")

    let pushTrigger = app.buttons["e2e.circleActivityPush"]
    XCTAssertTrue(pushTrigger.waitForExistence(timeout: 5), "Expected e2e circle activity push trigger")
    pushTrigger.tap()

    let pushedNotif = app.buttons["circle.notification.push-1"]
    XCTAssertTrue(pushedNotif.waitForExistence(timeout: 10), "Expected push-refreshed Circle notification row")
    XCTAssertTrue(pushedNotif.label.contains("Bob") && pushedNotif.label.contains("Family") && pushedNotif.label.contains("replied"), "Push notification should reflect Bob replied in Family activity")
  }

  /// 7. Account switch/removal: prior Circle content disappears.
  func testAccountSwitchPurgesPriorCircleContentAndSwitchBackReloads() throws {
    launchWithCircles()

    openCirclesFeed()
    let alicePost = app.staticTexts["Alice secret notes"]
    XCTAssertTrue(alicePost.waitForExistence(timeout: 5), "Expected Alice secret notes post in Alice Circles feed")

    // Pop back to Home
    popToHome()
    switchAccount(to: "Bob, @bob.test")

    // Bob Circles feed: Family is present, Alice-only post is absent
    openCirclesFeed()
    let familyPost = app.staticTexts["Welcome to Family Circle"]
    XCTAssertTrue(familyPost.waitForExistence(timeout: 5), "Expected Family post in Bob Circles feed")
    XCTAssertFalse(app.staticTexts["Alice secret notes"].exists, "Alice-only post must not be visible in Bob Circles feed")

    // Pop back to Home
    popToHome()
    // Switch back to Alice
    switchAccount(to: "Alice, @alice.test")

    openCirclesFeed()
    let restoredAlicePost = app.staticTexts["Alice secret notes"]
    XCTAssertTrue(restoredAlicePost.waitForExistence(timeout: 5), "Expected Alice secret notes post to reload after switching back")
  }

  /// 8. Removal disclosure copy is displayed in Circle management
  func testMemberRemovalDisclosure() throws {
    launchWithCircles()
    tapTab("Notifications")

    let inviteRow = app.buttons["circle.notification.notif-1"]
    XCTAssertTrue(inviteRow.waitForExistence(timeout: 5), "Expected invite notification row")
    inviteRow.tap()

    openCircleManagement()

    app.swipeUp()
    let removeDisclosure = app.otherElements["Circle privacy and membership disclosures"]
    XCTAssertTrue(removeDisclosure.waitForExistence(timeout: 5), "Expected Circle privacy and membership disclosures section")
    let removeDisclosureText = app.staticTexts["Removed members cannot access future posts, but prior downloads cannot be recalled."]
    XCTAssertTrue(removeDisclosureText.waitForExistence(timeout: 5), "Expected exact remove member disclosure copy")
  }
}
