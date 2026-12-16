import XCTest

final class LifecycleUITests: XCTestCase {
    @MainActor func testExtensionCenterInstallsAndPresentsFiles() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        let settings = app.buttons["settingsMenu"]
        XCTAssertTrue(settings.waitForExistence(timeout: 20))
        let rect = settings.frame
        XCTAssertTrue(app.frame.contains(rect))
        app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: rect.midX, dy: rect.midY)).tap()
        let center = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "反推扩展")).firstMatch
        XCTAssertTrue(center.waitForExistence(timeout: 8), app.debugDescription)
        center.tap()
        let entry=app.buttons["extensionImport"]
        XCTAssertTrue(entry.waitForExistence(timeout:8))
        for id in ["legacyModules","installStyleSkill","installArtistMix","nativeStylePlugin"] {
            XCTAssertFalse(app.descendants(matching:.any).matching(identifier:id).firstMatch.exists)
        }
        app.buttons["extensionImport"].tap()
        let cancel = app.navigationBars.buttons.matching(
            NSPredicate(format: "label IN %@", ["取消", "Cancel", "关闭", "Close"])
        ).firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 60), app.debugDescription)
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout: 15))
        XCTAssertTrue(entry.waitForExistence(timeout:8))
        let example=app.buttons["加载示例插件"]
        XCTAssertTrue(example.waitForExistence(timeout:8))
        example.tap()
        let remove=app.buttons["删除构图观察"]
        XCTAssertTrue(remove.waitForExistence(timeout: 8), app.debugDescription)
        remove.tap()
        let confirm = app.alerts["删除扩展？"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.buttons["取消"].tap()
        XCTAssertTrue(remove.exists)
        remove.tap()
        confirm.buttons["删除"].tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(entry.exists)
    }

    @MainActor func testRelaunchNavigationAndBackground() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        XCTAssertTrue(app.buttons["tab-0"].waitForExistence(timeout: 20))
        for round in 0..<3 {
            for tab in [6,2,3,5,0] {
                let button = app.buttons["tab-\(tab)"]
                XCTAssertTrue(button.waitForExistence(timeout: 8))
                button.tap()
                if tab==5 { XCTAssertTrue(app.textFields["leisure-address"].waitForExistence(timeout:6)) }
                if tab==6 {
                    XCTAssertTrue(app.buttons["source-1"].waitForExistence(timeout:8))
                    app.buttons["source-1"].tap()
                    XCTAssertTrue(app.staticTexts["画师检索"].waitForExistence(timeout:8))
                    app.buttons["source-4"].tap()
                    XCTAssertTrue(app.staticTexts["学习中心"].waitForExistence(timeout:8))
                    app.buttons["source-6"].tap()
                    XCTAssertTrue(app.buttons["library-index"].waitForExistence(timeout:8))
                    if round==0 {
                        let vision=app.buttons["vision-center"]
                        XCTAssertTrue(vision.waitForExistence(timeout:8))
                        vision.tap()
                        XCTAssertTrue(app.buttons["画法档案"].waitForExistence(timeout:8))
                        app.buttons["画法档案"].tap()
                        XCTAssertTrue(app.textFields.firstMatch.waitForExistence(timeout:8))
                        app.buttons["完成"].firstMatch.tap()
                        XCTAssertTrue(vision.waitForExistence(timeout:8))
                    }
                }
                XCTAssertEqual(app.state, .runningForeground)
            }
            app.buttons["history"].tap()
            let close = app.buttons["logsClose"]
            XCTAssertTrue(close.waitForExistence(timeout: 6))
            close.tap()
            XCTAssertTrue(close.waitForNonExistence(timeout: 6), String(app.debugDescription.prefix(4000)))
            if round == 0 {
                let settings = app.buttons["settingsMenu"]
                XCTAssertTrue(settings.waitForExistence(timeout: 6))
                let rect = settings.frame
                XCTAssertTrue(app.frame.contains(rect))
                app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: rect.midX, dy: rect.midY)).tap()
                let open = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "连接与参数")).firstMatch
                XCTAssertTrue(open.waitForExistence(timeout: 6), String(app.debugDescription.prefix(4000)))
                open.tap()
                let save = app.buttons["settingsSave"]
                XCTAssertTrue(save.waitForExistence(timeout: 6))
                save.tap()
                XCTAssertTrue(save.waitForNonExistence(timeout: 6), String(app.debugDescription.prefix(4000)))
            }
            XCUIDevice.shared.press(.home)
            let deadline = Date(timeIntervalSinceNow: 15)
            var observed = app.state
            while observed == .runningForeground && Date() < deadline {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
                observed = app.state
            }
            print("Home cycle \(round + 1) app state \(observed.rawValue)")
            XCTAssertTrue(observed == .runningBackground || observed == .runningBackgroundSuspended, "Unexpected state after Home: \(observed.rawValue)")
            app.activate()
            XCTAssertTrue(app.wait(for: .runningForeground, timeout: 12))
            XCTAssertTrue(app.buttons["tab-0"].waitForExistence(timeout: 12))
        }
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["tab-0"].waitForExistence(timeout: 15))
        XCTAssertEqual(app.state, .runningForeground)
    }

    @MainActor func testMobileDanAuthorizationOpensUnboundWithoutUpload() throws {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        defer { app.terminate() }
        let menu=app.buttons["settingsMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout:20))
        let settings=app.descendants(matching:.any).matching(NSPredicate(format:"label == %@", "连接与参数")).firstMatch
        for _ in 0..<2 {
            let rect=menu.frame
            app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:rect.midX,dy:rect.midY)).tap()
            if settings.waitForExistence(timeout:8) { break }
        }
        XCTAssertTrue(settings.exists)
        settings.tap()
        let entry=app.descendants(matching:.any).matching(NSPredicate(format:"label == %@", "D 站登录与授权")).firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout:12))
        entry.tap()
        XCTAssertTrue(app.navigationBars["D 站登录与授权"].waitForExistence(timeout:10))
        let save=app.buttons["danVerifyKey"]
        if !save.waitForExistence(timeout:3) { app.swipeUp() }
        XCTAssertTrue(save.waitForExistence(timeout:8))
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(app.switches["独立反推时自动查同图"].exists)
    }
}

extension LifecycleUITests {
    @MainActor func testNodeSettingsUsesDedicatedAccount() throws {
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        defer { app.terminate() }
        let menu = app.buttons["settingsMenu"]
        XCTAssertTrue(menu.waitForExistence(timeout:20))
        let rect = menu.frame
        XCTAssertTrue(app.frame.contains(rect))
        app.coordinate(withNormalizedOffset:.zero).withOffset(CGVector(dx:rect.midX,dy:rect.midY)).tap()
        let settings = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@", "连接与参数")).firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:8))
        settings.tap()
        let link = app.descendants(matching:.any).matching(NSPredicate(format:"label == %@", "检索节点")).firstMatch
        XCTAssertTrue(link.waitForExistence(timeout:8))
        link.tap()
        XCTAssertTrue(app.buttons["复制本机 SSH 公钥"].waitForExistence(timeout:8))
        XCTAssertTrue(app.buttons["enableResearchNode"].waitForExistence(timeout:8))
    }
    @MainActor func testDreamWorkbenchAndResolutionControl() throws {
        let app=XCUIApplication()
        app.launchArguments=["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch();defer { app.terminate() }
        XCTAssertTrue(app.staticTexts["反推工坊"].waitForExistence(timeout:20))
        let start=app.buttons["开始反推"]
        XCTAssertTrue(start.waitForExistence(timeout:8))
        let picture=XCTAttachment(data:app.screenshot().pngRepresentation,uniformTypeIdentifier:"public.png")
        picture.name="DreamWorkbench.png";picture.lifetime = .keepAlways;add(picture)
        let size=app.buttons["generationSize"]
        XCTAssertTrue(size.waitForExistence(timeout:8));size.tap()
        let landscape=app.buttons["横幅高清 · 1536 × 1024"]
        XCTAssertTrue(landscape.waitForExistence(timeout:8));landscape.tap()
        let selected=NSPredicate(format:"value == %@", "1536 × 1024")
        XCTAssertEqual(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:selected,object:size)],timeout:8),.completed,app.debugDescription)
        app.terminate();app.launch()
        XCTAssertTrue(size.waitForExistence(timeout:15))
        XCTAssertEqual(size.value as? String,"1536 × 1024",app.debugDescription)
    }
}

extension LifecycleUITests {
    @MainActor func testIndependentCreator55OpensWithoutPhotoOrAPI() {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        let tab=app.buttons["tab-7"]
        XCTAssertTrue(tab.waitForExistence(timeout:20))
        tab.tap()
        XCTAssertTrue(app.textFields["creator-name"].waitForExistence(timeout:12))
        let style=app.buttons["creator-styles"]
        XCTAssertTrue(style.waitForExistence(timeout:8))
        let preview=XCTAttachment(data:app.screenshot().pngRepresentation,uniformTypeIdentifier:"public.png")
        preview.name="ArtistCreator.png"
        preview.lifetime = .keepAlways
        add(preview)
        style.tap()
        let close=app.buttons["creator-palette-close"]
        XCTAssertTrue(close.waitForExistence(timeout:12))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout:8))
        app.buttons["tab-0"].tap()
        XCTAssertTrue(app.buttons["generationSize"].waitForExistence(timeout:12))
    }
}

extension LifecycleUITests {
    @MainActor func testDirector60ControlsOpenWithoutStartingTask() {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["-AppleLanguages","(zh-Hans)","-AppleLocale","zh_CN"]
        app.launch()
        defer {app.terminate()}
        XCTAssertTrue(app.staticTexts["反推工坊"].waitForExistence(timeout:20))
        let button=app.buttons["director-settings"]
        XCTAssertTrue(button.waitForExistence(timeout:10))
        if !button.isHittable {app.swipeUp()}
        button.tap()
        let close=app.buttons["director-settings-close"]
        XCTAssertTrue(close.waitForExistence(timeout:10),app.debugDescription)
        for target in ["director-search","director-parameters","director-size-lock"] {
            let field=app.descendants(matching:.any).matching(identifier:target).firstMatch
            if !field.waitForExistence(timeout:4) {app.swipeUp()}
            XCTAssertTrue(field.waitForExistence(timeout:6),app.debugDescription)
        }
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout:8))
        XCTAssertTrue(app.buttons["开始反推"].exists)
        XCTAssertFalse(app.buttons["确认测一张"].exists)
    }
}
