//
//  RelayE2EUITests.swift
//  Relay end-to-end UI tests. Run with Tools/E2E/run.sh.
//
//  Drives the installed Relay app against the real BoxJS backend script, served by
//  Server/e2e-server.mjs with data as the web UI, scripts and older clients leave it,
//  and checks both what the app shows and what it writes back.
//

import XCTest

final class RelayE2EUITests: XCTestCase {
    static let server = URL(string: ProcessInfo.processInfo.environment["RELAY_E2E_SERVER"] ?? "http://127.0.0.1:8124")!
    static let testSubscription = "Relay E2E 订阅"
    static let plainSubscription = "E2E 常规订阅"
    var app: XCUIApplication!

    override func setUpWithError() throws {
        continueAfterFailure = false
        // test61 needs every subscription source reachable by BoxJS.
        try post(name.contains("test61") ? "/__e2e/reset?reachable=1" : "/__e2e/reset")
        app = XCUIApplication(bundleIdentifier: "net.sodion.relay-app")
        app.launchArguments = ["-apiUrl", Self.server.absoluteString]
        if ["test87", "test88", "test89", "test90", "test91", "test92"].contains(where: { name.contains($0) }) {
            app.launchArguments += ["-RelayAssistantKey", "e2e-key"]
        }
        app.launch()
    }

    // MARK: - Loading

    func test10_livedInDataLoads() throws {
        XCTAssertTrue(app.staticTexts["偏好设置"].waitForExistence(timeout: 10),
                      "favorites load although a script wrote isMute: \"true\" and favapps holds a null")
        XCTAssertTrue(app.staticTexts["E2E 设置"].exists)
        app.tabBars.buttons["Subs"].tap()
        XCTAssertTrue(app.staticTexts[Self.testSubscription].waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[Self.plainSubscription].exists)
        app.staticTexts[Self.testSubscription].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["数字ID应用"].waitForExistence(timeout: 5), "an app with a numeric id is listed")
        screenshot("subscription")
    }

    // MARK: - Settings

    func test20_settingsShowStoredValues() throws {
        openTestApp()
        XCTAssertEqual(app.textFields.firstMatch.value as? String, "2000", "a number stored in a text setting is shown")
        XCTAssertEqual(app.switches.firstMatch.value as? String, "1", "\"true\" stored as text turns the switch on")
        XCTAssertTrue(app.buttons["选项一"].exists && app.buttons["选项二"].exists, "numeric radio keys still give options")
        XCTAssertTrue(app.buttons["选项Y"].exists, "options named by a data key are resolved, and the stored choice shown")
        XCTAssertTrue(app.staticTexts["7"].exists, "a setting whose name is a number is rendered")
        XCTAssertTrue(app.staticTexts["run.js"].exists, "a script without a name is named after its file")
        // The option rows do not expose their selection to accessibility; see the screenshot.
        screenshot("settings")
    }

    func test30_saveWritesWhatTheWebUIWrites() throws {
        openTestApp()
        app.switches.firstMatch.tap()                  // "true" → off
        app.buttons["选项一"].tap()                     // numeric option key 1
        app.buttons["plus"].firstMatch.tap()           // number stored as "3" → 4
        let saveButton = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "保存")).firstMatch
        XCTAssertTrue(saveButton.waitForExistence(timeout: 5))
        XCTAssertEqual(saveButton.label, "保存，有未保存的改动", "the edits are detected as changes")
        saveButton.tap()

        let save = try waitForWrite { $0.path == "/api/save" }
        XCTAssertEqual(save.pairs.count, 3, "only the edited settings are sent: \(save.pairs)")
        XCTAssertEqual(save.pairs["e2e_bool"] as? String, "false", "Booleans are saved as text, like the web UI")
        XCTAssertEqual(save.pairs["e2e_radio"] as? String, "1", "a numeric option key is saved as text")
        XCTAssertEqual(save.pairs["e2e_number"] as? String, "4", "numbers are saved as text, without a fraction")
        XCTAssertEqual(try storedValue("e2e_bool") as? String, "false")
        XCTAssertEqual(try storedValue("e2e_number") as? String, "4")
        XCTAssertEqual(saveButton.label, "保存", "saved values become the new baseline")
    }

    func test31_revertRestoresTheValuesThemselves() throws {
        openTestApp()
        let toggle = app.switches.firstMatch
        toggle.tap()
        XCTAssertEqual(toggle.value as? String, "0")
        app.buttons["撤销"].tap()
        XCTAssertEqual(toggle.value as? String, "1", "a switch reverted from \"true\" text is on again")
        XCTAssertEqual(app.textFields.firstMatch.value as? String, "2000")
    }

    // MARK: - Sessions

    func test40_snapshotKeepsOtherSessionsAsStored() throws {
        openTestApp()
        app.buttons["克隆"].firstMatch.tap()
        let save = try waitForWrite { $0.path == "/api/save" && $0.pairs["chavy_boxjs_sessions"] != nil }
        let text = try XCTUnwrap(save.pairs["chavy_boxjs_sessions"] as? String)
        let sessions = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [[String: Any]])
        XCTAssertEqual(sessions.count, 2)

        let legacy = try XCTUnwrap(sessions.first { $0["id"] as? String == "legacy-session" })
        XCTAssertEqual(legacy["custom"] as? String, "keep-me", "fields Relay does not model survive")
        XCTAssertEqual((legacy["createTime"] as? NSNumber)?.int64Value, 1767225600000, "a numeric createTime stays a number")
        let legacyDatas = try XCTUnwrap(legacy["datas"] as? [[String: Any]])
        XCTAssertNil(legacyDatas.first { $0["key"] as? String == "e2e_unset" }?["val"], "an entry stored without val stays so")

        let snapshot = try XCTUnwrap(sessions.first { $0["id"] as? String != "legacy-session" })
        let snapshotDatas = try XCTUnwrap(snapshot["datas"] as? [[String: Any]])
        XCTAssertEqual(snapshotDatas.first { $0["key"] as? String == "e2e_unset" }?["val"] as? String, "",
                       "an unset key is recorded as \"\" (a null would not clear it when applied)")
    }

    func test41_switchingSessionClearsKeysItHadUnset() throws {
        openTestApp()
        app.buttons["切换"].firstMatch.tap()
        let use = try waitForWrite { $0.path.hasPrefix("/api/save?appid=") }
        XCTAssertEqual(use.pairs["e2e_cookie"] as? String, "cookie-B")
        XCTAssertEqual(use.pairs["e2e_unset"] as? String, "", "a value the session has unset is sent as \"\", never null")
        XCTAssertEqual(try storedValue("e2e_cookie") as? String, "cookie-B")
        XCTAssertEqual(try storedValue("e2e_unset") as? String, "", "the key is actually cleared in BoxJS")
    }

    // MARK: - Subscriptions

    func test50_addingASourceBoxJSCannotParse() throws {
        let before = try storedSubscriptions()
        let bomURL = Self.server.appendingPathComponent("__e2e/subs/bom.boxjs.json").absoluteString
        app.tabBars.buttons["Subs"].tap()
        app.buttons["Add"].tap()
        app.buttons["输入订阅地址"].tap()
        let alert = app.alerts["添加订阅"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        alert.textFields.firstMatch.typeText(bomURL)
        alert.buttons["确定"].tap()

        let update = try waitForWrite(timeout: 45) { $0.path == "/api/update" }
        let raw = try XCTUnwrap(writes().first { $0.path == "/api/addAppSubRaw" }, "Relay stored its own copy")
        XCTAssertEqual((raw.body as? [String: Any])?["id"] as? String, bomURL, "stored under the subscription's URL")
        let list = try XCTUnwrap((update.body as? [String: Any])?["val"] as? [[String: Any]])
        XCTAssertEqual(list.count, before.count + 1, "every entry is kept, plus the new one")
        XCTAssertEqual(list.filter { $0["url"] as? String == bomURL }.count, 1, "the new subscription is listed once")
        XCTAssertEqual(list.first?["url"] as? String, before.first?["url"] as? String, "order is unchanged")

        XCTAssertTrue(scrollTo(app.staticTexts["E2E BOM 订阅"]), "the subscription loads with its apps")
        screenshot("added-bom-subscription")
    }

    func test60_refreshAllWhenBoxJSCannotReachOneSource() throws {
        app.tabBars.buttons["Subs"].tap()
        XCTAssertTrue(app.staticTexts[Self.testSubscription].waitForExistence(timeout: 10))
        app.buttons["arrow.triangle.2.circlepath"].tap()
        XCTAssertTrue(toast(containing: "部分订阅刷新失败").waitForExistence(timeout: 45), "the partial failure is reported")
        screenshot("refresh-partial")
        XCTAssertTrue(app.staticTexts[Self.testSubscription].exists, "subscriptions stay listed")
        XCTAssertTrue(app.staticTexts[Self.plainSubscription].exists)
        sleep(3)
        XCTAssertFalse(toast(containing: "已刷新全部订阅").exists, "no success message follows a partial failure")
    }

    func test61_refreshAllWhenEverySourceIsReachable() throws {
        app.tabBars.buttons["Subs"].tap()
        XCTAssertTrue(app.staticTexts[Self.testSubscription].waitForExistence(timeout: 10))
        app.buttons["arrow.triangle.2.circlepath"].tap()
        XCTAssertTrue(toast(containing: "已刷新全部订阅").waitForExistence(timeout: 45), "a full refresh is announced")
        XCTAssertTrue(try writes().contains { $0.path == "/api/reloadAppSub" })
    }

    // MARK: - Assistant

    /// OpenAI Chat Completions: a read-only tool runs without asking, its result goes
    /// back to the model, and the Markdown reply (list, table, code block) renders.
    func test80_assistantChatCompletionsRunsToolsAndRendersMarkdown() throws {
        configureAssistant(style: "openAIChat", base: llmBase + "/v1")
        let suggestion = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "我收藏了哪些应用")).firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5), "an empty conversation offers suggestions")
        suggestion.tap()

        XCTAssertTrue(text(containing: "— e2e.settings").waitForExistence(timeout: 20),
                      "the reply lists the favorites the search_apps tool returned")
        XCTAssertTrue(text(containing: "收藏共").exists)
        XCTAssertTrue(app.buttons["复制代码"].firstMatch.exists, "the code block renders with its copy button")
        XCTAssertTrue(app.staticTexts["javascript"].firstMatch.exists, "the code block shows its language")
        XCTAssertTrue(text(containing: "Relay E2E 订阅").exists, "the table renders its cells")
        XCTAssertTrue(app.staticTexts["搜索应用"].firstMatch.exists, "the tool call is shown as a card")
        screenshot("assistant-chat")

        let calls = try llmRequests().filter { $0.path == "/v1/chat/completions" }
        XCTAssertEqual(calls.count, 2, "one request for the tool call, one with its result")
        XCTAssertEqual(calls[0].headers["authorization"] as? String, "Bearer e2e-key")
        let tools = calls[0].body["tools"] as? [[String: Any]] ?? []
        XCTAssertTrue(tools.contains { ($0["function"] as? [String: Any])?["name"] as? String == "search_apps" })
        let history = calls[1].body["messages"] as? [[String: Any]] ?? []
        XCTAssertEqual(history.first?["role"] as? String, "system")
        let result = try XCTUnwrap(history.first { $0["role"] as? String == "tool" })
        XCTAssertEqual(result["tool_call_id"] as? String, "call_e2e_1")
        XCTAssertTrue((result["content"] as? String ?? "").contains("e2e.settings"), "the real BoxJS data was sent back")
        let reply = try XCTUnwrap(history.first { $0["role"] as? String == "assistant" })
        XCTAssertEqual(reply["reasoning_content"] as? String, "先查询收藏的应用。", "streamed reasoning is echoed back")
    }

    /// OpenAI Responses: a write waits for approval, then really lands in BoxJS.
    func test81_assistantResponsesWritesAfterApproval() throws {
        configureAssistant(style: "openAIResponses", base: llmBase + "/v1")
        ask("Please set number to 5")

        let allow = app.buttons["允许一次"]
        XCTAssertTrue(allow.waitForExistence(timeout: 20), "save_data asks before writing")
        XCTAssertTrue(text(containing: "写入 1 个数据键").exists, "the approval says what will be written")
        XCTAssertNotEqual(try storedValue("e2e_number") as? String, "5", "nothing is written before approval")
        screenshot("assistant-approval")
        allow.tap()

        XCTAssertTrue(text(containing: "已改为 5").waitForExistence(timeout: 20))
        XCTAssertEqual(try storedValue("e2e_number") as? String, "5", "the approved write reached BoxJS")
        let save = try waitForWrite { $0.path == "/api/save" }
        XCTAssertEqual(save.pairs["e2e_number"] as? String, "5", "written as text, like the web UI")

        let calls = try llmRequests().filter { $0.path == "/v1/responses" }
        XCTAssertEqual(calls.count, 2)
        XCTAssertNotNil(calls[0].body["instructions"] as? String, "the system prompt goes in instructions")
        let input = calls[1].body["input"] as? [[String: Any]] ?? []
        let output = try XCTUnwrap(input.first { $0["type"] as? String == "function_call_output" })
        XCTAssertEqual(output["call_id"] as? String, "call_e2e_1")
        XCTAssertTrue(input.contains { $0["type"] as? String == "function_call" }, "the call is replayed before its output")
    }

    /// Anthropic Messages: thinking is shown and replayed with its signature; a denied
    /// write changes nothing and the model is told so.
    func test82_assistantAnthropicThinkingAndDeniedWrite() throws {
        configureAssistant(style: "anthropic", base: llmBase)
        let before = try storedValue("e2e_number") as? String
        ask("Which favorites do I have?")
        XCTAssertTrue(text(containing: "— e2e.settings").waitForExistence(timeout: 20))
        XCTAssertTrue(app.buttons["思考过程"].firstMatch.exists, "the thinking block is shown, collapsed")

        ask("Please set number to 5")
        let deny = app.buttons["拒绝"]
        XCTAssertTrue(deny.waitForExistence(timeout: 20))
        deny.tap()
        XCTAssertTrue(text(containing: "未修改").waitForExistence(timeout: 20))
        XCTAssertEqual(try storedValue("e2e_number") as? String, before, "a denied write changes nothing")
        screenshot("assistant-anthropic")

        let calls = try llmRequests().filter { $0.path == "/v1/messages" }
        XCTAssertEqual(calls.count, 4, "two turns of two requests each")
        XCTAssertEqual(calls[0].headers["x-api-key"] as? String, "e2e-key")
        XCTAssertEqual(calls[0].headers["anthropic-version"] as? String, "2026-10-21")
        XCTAssertNil(calls[0].headers["anthropic-beta"], "no Anthropic-only beta on a compatible service")
        XCTAssertNil(calls[0].body["fallbacks"])

        let history = calls[3].body["messages"] as? [[String: Any]] ?? []
        let blocks = history.flatMap { $0["content"] as? [[String: Any]] ?? [] }
        let thinking = try XCTUnwrap(blocks.first { $0["type"] as? String == "thinking" })
        XCTAssertEqual(thinking["signature"] as? String, "e2e-sig", "thinking is replayed with its signature")
        let denied = try XCTUnwrap(blocks.last { $0["type"] as? String == "tool_result" })
        XCTAssertEqual(denied["is_error"] as? Bool, true, "the denied call is reported as an error result")
        XCTAssertEqual(denied["content"] as? String, "用户拒绝执行此操作。")
        let roles = history.compactMap { $0["role"] as? String }
        XCTAssertEqual(roles, ["user", "assistant", "user", "assistant", "user", "assistant", "user"],
                       "roles alternate, each tool result in the user turn after its call")
    }

    /// export_file writes BoxJS values straight to a file the user can open.
    func test83_assistantExportsAFile() throws {
        configureAssistant(style: "openAIChat", base: llmBase + "/v1")
        ask("Please export my data")
        XCTAssertTrue(text(containing: "已导出 e2e-export.json").waitForExistence(timeout: 20))

        let open = app.buttons["预览 e2e-export.json"]
        XCTAssertTrue(open.exists, "the exported file is shown as a card")
        XCTAssertTrue(app.buttons["分享 e2e-export.json"].exists)
        screenshot("assistant-export")

        let calls = try llmRequests().filter { $0.path == "/v1/chat/completions" }
        let history = calls.last?.body["messages"] as? [[String: Any]] ?? []
        let result = try XCTUnwrap(history.first { $0["role"] as? String == "tool" }?["content"] as? String)
        let output = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.utf8)) as? [String: Any])
        XCTAssertEqual(output["file"] as? String, "e2e-export.json")
        XCTAssertGreaterThan((output["bytes"] as? NSNumber)?.intValue ?? 0, 20, "the file holds the two values")

        open.tap()
        XCTAssertTrue(app.otherElements["QLPreviewControllerView"].waitForExistence(timeout: 10), "the file opens in Quick Look")
        let cookie = app.textViews.matching(NSPredicate(format: "label CONTAINS %@", "\"e2e_cookie\" : \"cookie-A\"")).firstMatch
        XCTAssertTrue(cookie.waitForExistence(timeout: 5), "the file holds the stored value, read from BoxJS")
        screenshot("assistant-export-preview")
        app.buttons["QLOverlayDoneButtonAccessibilityIdentifier"].tap()
        XCTAssertTrue(open.waitForExistence(timeout: 5), "closing Quick Look returns to the chat")
    }

    /// A photo from the library reaches the model as an image, in Anthropic's shape.
    func test84_assistantSendsAPhoto() throws {
        configureAssistant(style: "anthropic", base: llmBase)
        app.buttons["添加附件"].tap()
        app.buttons["照片"].tap()

        // The system picker: each library photo is a grid image; simulators ship with samples.
        let photo = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        guard photo.waitForExistence(timeout: 15) else {
            throw XCTSkip("the simulator's photo library is empty")
        }
        // The picker runs out of process; its cells report themselves as not hittable.
        photo.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        let done = app.buttons.matching(NSPredicate(format: "label IN %@ AND isEnabled == true",
                                                    ["Done", "Add", "完成", "添加"])).firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5), "selecting a photo enables the picker's confirm button")
        done.tap()

        let chip = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label ENDSWITH %@", "附件 ", ".jpg")).firstMatch
        XCTAssertTrue(chip.waitForExistence(timeout: 10), "the photo is attached as a JPEG")
        ask("What is in this photo?")
        XCTAssertTrue(text(containing: "收到 1 张图片（image/jpeg）").waitForExistence(timeout: 20),
                      "the model received exactly one JPEG")
        XCTAssertFalse(app.buttons["移除 \(chip.label.dropFirst(3))"].exists, "sending clears the pending attachments")
        screenshot("assistant-photo")

        let call = try XCTUnwrap(try llmRequests().last { $0.path == "/v1/messages" })
        let user = try XCTUnwrap((call.body["messages"] as? [[String: Any]])?.last)
        let blocks = user["content"] as? [[String: Any]] ?? []
        let image = try XCTUnwrap(blocks.first, "the image comes first")
        XCTAssertEqual(image["type"] as? String, "image")
        let data = ((image["source"] as? [String: Any])?["data"] as? String) ?? ""
        XCTAssertNotNil(Data(base64Encoded: data).flatMap(UIImage.init(data:)), "a decodable image was sent")
        XCTAssertTrue((blocks.last?["text"] as? String ?? "").contains("kind=\"image\""), "the text names the attachment")
    }

    /// "总是允许" on the card is remembered: the next write runs without asking, the
    /// settings list it, and "总是拒绝" there refuses without asking.
    func test85_assistantRemembersToolPermissions() throws {
        configureAssistant(style: "openAIChat", base: llmBase + "/v1")
        ask("Please set number to 6")
        let always = app.buttons["总是允许"]
        XCTAssertTrue(always.waitForExistence(timeout: 20), "the card offers to always allow")
        XCTAssertTrue(app.buttons["允许一次"].exists)
        screenshot("assistant-approval-choices")
        always.tap()
        XCTAssertTrue(text(containing: "已改为 6").waitForExistence(timeout: 20))
        XCTAssertEqual(try storedValue("e2e_number") as? String, "6")

        ask("Please set number to 7")
        XCTAssertTrue(text(containing: "已改为 7").waitForExistence(timeout: 20), "the second write runs without asking")
        XCTAssertFalse(app.buttons["允许一次"].exists, "no approval card this time")
        XCTAssertEqual(try storedValue("e2e_number") as? String, "7")

        // The settings record the decision; set this tool to always deny.
        app.buttons["助手设置"].tap()
        let permissions = app.buttons["assistant.permissions"]
        XCTAssertTrue(scrollTo(permissions), "the tool permissions row")
        XCTAssertTrue(permissions.label.contains("1 项总是允许"), "summary: \(permissions.label)")
        permissions.tap()
        let picker = app.buttons["assistant.permission.save_data"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        XCTAssertTrue(picker.label.contains("总是允许") || (picker.value as? String ?? "").contains("总是允许"),
                      "save_data is listed as always allowed: \(picker.label) / \(String(describing: picker.value))")
        screenshot("assistant-permissions")
        picker.tap()
        let deny = app.buttons["总是拒绝"].firstMatch
        XCTAssertTrue(deny.waitForExistence(timeout: 5))
        deny.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(permissions.waitForExistence(timeout: 5))
        XCTAssertTrue(permissions.label.contains("1 项总是拒绝"), "summary: \(permissions.label)")
        app.navigationBars.buttons["取消"].tap()

        ask("Please set number to 8")
        XCTAssertTrue(text(containing: "未修改：用户已在设置中拒绝").waitForExistence(timeout: 20),
                      "the model is told the settings refuse the write")
        XCTAssertFalse(app.buttons["允许一次"].exists, "refused without asking")
        XCTAssertEqual(try storedValue("e2e_number") as? String, "7", "nothing written")
    }

    // MARK: - iCloud

    /// iCloud through a folder standing in for the iCloud container: BoxJS backups are
    /// copied there, one another device uploaded is restored into BoxJS, and settings
    /// another device changed later replace this device's.
    func test86_cloudKeepsBackupsAndSettings() throws {
        let cloud = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("relay-cloud-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: cloud, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: cloud) }

        // Another device changed the assistant's configuration an hour from now.
        let later = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3600))
        let ipadConfig = #"{"style":"anthropic","anthropic":{"baseURL":"https://ipad.example","model":"ipad-model"}}"#
        try writeJSON(["deviceID": "e2e-ipad", "deviceName": "E2E iPad", "items": [
            "assistant.config": ["modifiedAt": later, "value": Data(ipadConfig.utf8).base64EncodedString()],
        ]], to: cloud.appendingPathComponent("Settings/e2e-ipad.json"))

        app.terminate()
        app.launchArguments += ["-RelayCloudDirectory", cloud.path]
        app.launch()
        app.tabBars.buttons["Profile"].tap()
        let entry = app.buttons["profile.cloud"]
        XCTAssertTrue(scrollTo(entry), "the iCloud entry in Profile")
        entry.tap()

        // Backups: BoxJS's backup is copied to iCloud with its content.
        turnOn(app.switches["cloud.backups"])
        let uploaded = cloud.appendingPathComponent("Backups/e2e-backup/content.json")
        XCTAssertTrue(waitForFile(uploaded), "the BoxJS backup was copied to iCloud")
        let content = try JSONSerialization.jsonObject(with: Data(contentsOf: uploaded)) as? [String: Any] ?? [:]
        XCTAssertEqual(content["e2e_cookie"] as? String, "cookie-A", "with the data BoxJS backed up")
        let info = try JSONSerialization.jsonObject(with: Data(contentsOf: cloud.appendingPathComponent("Backups/e2e-backup/info.json"))) as? [String: Any]
        XCTAssertEqual(info?["name"] as? String, "E2E 备份")
        XCTAssertEqual(info?["env"] as? String, "Surge", "the BoxJS index fields travel along")
        let mine = app.buttons["cloud.backup.e2e-backup"]
        XCTAssertTrue(mine.waitForExistence(timeout: 10))
        XCTAssertTrue(mine.label.contains("本机已有"), mine.label)

        // A backup another device uploaded: the same data with another cookie.
        var other = content
        other["e2e_cookie"] = "cookie-from-ipad"
        try writeJSON(other, to: cloud.appendingPathComponent("Backups/ipad-backup/content.json"))
        try writeJSON(["id": "ipad-backup", "name": "iPad 备份", "createTime": "2026-11-20T08:00:00.000Z",
                       "tags": ["Loon"], "deviceID": "e2e-ipad", "deviceName": "E2E iPad",
                       "uploadedAt": later, "contentBytes": 100],
                      to: cloud.appendingPathComponent("Backups/ipad-backup/info.json"))
        app.buttons["立即同步"].tap()
        let theirs = app.buttons["cloud.backup.ipad-backup"]
        XCTAssertTrue(theirs.waitForExistence(timeout: 10), "the other device's backup is listed")
        XCTAssertTrue(theirs.label.contains("可恢复") && theirs.label.contains("来自 E2E iPad"), theirs.label)
        screenshot("cloud-backups")

        theirs.tap()
        app.buttons["恢复到这个备份"].tap()
        let confirm = app.alerts.buttons["恢复"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5), "restoring asks first")
        confirm.tap()
        let imported = try waitForWrite { $0.path == "/api/impGlobalBak" }
        XCTAssertEqual((imported.body as? [String: Any])?["id"] as? String, "ipad-backup", "imported under its own id")
        XCTAssertEqual((imported.body as? [String: Any])?["name"] as? String, "iPad 备份")
        _ = try waitForWrite { $0.path == "/api/revertGlobalBak" }
        XCTAssertEqual(try storedValue("e2e_cookie") as? String, "cookie-from-ipad", "BoxJS now holds the restored data")
        XCTAssertTrue(app.buttons["cloud.backup.ipad-backup"].label.contains("本机已有"))

        // Settings: the other device's later change applies here, and this device
        // publishes its own document carrying it.
        turnOn(app.switches["cloud.settings"])
        let deadline = Date().addingTimeInterval(15)
        var published: [String: Any]?
        repeat {
            let files = (try? FileManager.default.contentsOfDirectory(atPath: cloud.appendingPathComponent("Settings").path)) ?? []
            if let file = files.first(where: { $0.hasSuffix(".json") && $0 != "e2e-ipad.json" }) {
                published = try? JSONSerialization.jsonObject(with: Data(contentsOf: cloud.appendingPathComponent("Settings/\(file)"))) as? [String: Any]
            }
            if published == nil { Thread.sleep(forTimeInterval: 0.5) }
        } while published == nil && Date() < deadline
        let items = try XCTUnwrap(published?["items"] as? [String: Any], "this device published its settings")
        let config = try XCTUnwrap((items["assistant.config"] as? [String: Any])?["value"] as? String)
        let decoded = String(decoding: Data(base64Encoded: config) ?? Data(), as: UTF8.self)
        XCTAssertTrue(decoded.contains("ipad-model"), "the later configuration from the other device was applied: \(decoded)")
        XCTAssertNotNil(items["boxjs.apiUrl"], "the BoxJS address is offered to new devices")

        // Leave sync off for the other tests.
        turnOff(app.switches["cloud.settings"])
        turnOff(app.switches["cloud.backups"])
    }

    func test87_assistantRecoversBackgroundResponseAfterRelaunch() throws {
        try checkBackgroundRecovery(relaunch: true)
    }

    func test88_assistantRecoversBackgroundResponseWithOpenStream() throws {
        try checkBackgroundRecovery(relaunch: false)
    }

    private func checkBackgroundRecovery(relaunch: Bool) throws {
        configureAssistant(style: "openAIResponses", base: llmBase + "/v1", background: true)
        if app.staticTexts["Background response recovery"].exists {
            let stop = app.buttons["停止"]
            if stop.exists { stop.tap() }
            app.buttons["新对话"].tap()
        }
        ask("Background response recovery")
        XCTAssertTrue(text(containing: "Background response started.").waitForExistence(timeout: 15))

        XCUIDevice.shared.press(.home)
        if relaunch {
            app.terminate()
            app.launch()
            app.tabBars.buttons["AI"].tap()
        } else {
            // The POST never closes. Retrieval is the only way to see the answer.
            Thread.sleep(forTimeInterval: 3.5)
            app.activate()
        }

        XCTAssertTrue(text(containing: "Background response recovered.").waitForExistence(timeout: 15))
        let calls = try llmRequests()
        let creates = calls.filter { $0.path == "/v1/responses" }
        XCTAssertEqual(creates.count, 1, "recovery must not submit a second generation")
        XCTAssertEqual(creates.first?.body["background"] as? Bool, true)
        XCTAssertTrue(calls.contains { $0.path == "/v1/responses/resp_e2e_background" })
        configureAssistant(style: "openAIResponses", base: llmBase + "/v1")
    }

    func test89_assistantContinuesReadOnlyToolInBackground() throws {
        configureAssistant(style: "openAIChat", base: llmBase + "/v1")
        ask("Background favorites")
        XCTAssertTrue(text(containing: "我先查一下你的收藏").waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        let deadline = Date().addingTimeInterval(12)
        var calls = try llmRequests()
        while calls.count < 2 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.3)
            calls = try llmRequests()
        }
        XCTAssertEqual(calls.count, 2, "Relay submitted the tool result before returning to the foreground")
        XCTAssertNil(calls.last?.body["background"])
        let messages = calls.last?.body["messages"] as? [[String: Any]]
        XCTAssertEqual(messages?.last?["role"] as? String, "tool")
        app.activate()
        XCTAssertTrue(text(containing: "— e2e.settings").waitForExistence(timeout: 10))
    }

    func test90_assistantRestoresApprovalWithoutReplayingWrite() throws {
        configureAssistant(style: "openAIChat", base: llmBase + "/v1")
        ask("Background set number to 9")
        XCTAssertTrue(text(containing: "我来把数字设置改成 9").waitForExistence(timeout: 10))
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 4)
        XCTAssertNotEqual(try storedValue("e2e_number") as? String, "9")
        app.terminate()
        app.launch()
        app.tabBars.buttons["AI"].tap()
        let allow = app.buttons["允许一次"]
        XCTAssertTrue(allow.waitForExistence(timeout: 10))
        XCTAssertEqual(try llmRequests().count, 1)
        XCTAssertNotEqual(try storedValue("e2e_number") as? String, "9")
        allow.tap()
        XCTAssertTrue(text(containing: "已改为 9").waitForExistence(timeout: 10))
        XCTAssertEqual(try storedValue("e2e_number") as? String, "9")
        XCTAssertEqual(try llmRequests().count, 2)
    }

    func test91_assistantBackgroundModeCanHideLiveActivity() throws {
        guard #available(iOS 16.2, *) else { throw XCTSkip("Live Activities unavailable") }
        configureAssistant(style: "openAIChat", base: llmBase + "/v1")
        let picker = app.buttons["assistant.backgroundMode"]
        let settings = app.buttons["助手设置"]
        func openMode() {
            XCTAssertTrue(settings.waitForExistence(timeout: 5))
            settings.tap()
            XCTAssertTrue(scrollTo(picker))
            if !picker.isHittable { app.swipeUp() }
            XCTAssertTrue(picker.isHittable)
        }
        openMode()
        picker.tap()
        if #available(iOS 26.0, *) {
            XCTAssertTrue(app.buttons["系统持续处理"].waitForExistence(timeout: 3))
        }
        app.buttons["不显示实况窗"].tap()
        app.navigationBars.buttons["保存"].tap()
        openMode()
        XCTAssertTrue(text(containing: "不显示实况窗或灵动岛").waitForExistence(timeout: 3))
        picker.tap()
        app.buttons["普通实况窗"].tap()
        app.navigationBars.buttons["保存"].tap()
        openMode()
        XCTAssertTrue(text(containing: "不发送展开提醒").waitForExistence(timeout: 3))
        app.navigationBars.buttons["取消"].tap()
    }

    func test92_assistantNamesConversationFromFirstMessage() throws {
        configureAssistant(style: "openAIChat", base: llmBase + "/v1")
        if app.buttons["新对话"].isEnabled { app.buttons["新对话"].tap() }
        XCTAssertTrue(app.navigationBars["新对话"].waitForExistence(timeout: 5))
        let title = "Review BoxJS settings"
        ask("\(title)? Check for mistakes")
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
        XCTAssertTrue(text(containing: "E2E 模拟回复").waitForExistence(timeout: 10))
        ask("Reply with exactly OK")
        XCTAssertTrue(app.buttons["发送"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars[title].exists, "a follow-up keeps the original title")
        XCTAssertEqual(try llmRequests().count, 2, "naming a chat does not create a billable model request")
        screenshot("assistant-conversation-title")

        app.buttons["新对话"].tap()
        XCTAssertTrue(app.navigationBars["新对话"].waitForExistence(timeout: 5))
        app.buttons["历史对话"].tap()
        let saved = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", title)).firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        saved.tap()
        XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
    }

    private func writeJSON(_ object: Any, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: object).write(to: url)
    }

    private func waitForFile(_ url: URL, timeout: TimeInterval = 15) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while !FileManager.default.fileExists(atPath: url.path) {
            guard Date() < deadline else { return false }
            Thread.sleep(forTimeInterval: 0.5)
        }
        return true
    }

    private func turnOn(_ toggle: XCUIElement) { setSwitch(toggle, on: true) }
    private func turnOff(_ toggle: XCUIElement) { setSwitch(toggle, on: false) }

    private func setSwitch(_ toggle: XCUIElement, on: Bool) {
        XCTAssertTrue(toggle.waitForExistence(timeout: 10), "\(toggle) exists")
        let deadline = Date().addingTimeInterval(10)
        while !toggle.isEnabled && Date() < deadline { Thread.sleep(forTimeInterval: 0.3) }
        if (toggle.value as? String == "1") != on {
            // The switch itself sits at the row's trailing edge.
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
        }
        XCTAssertEqual(toggle.value as? String, on ? "1" : "0", "\(toggle) is \(on ? "on" : "off")")
    }

    private var llmBase: String { Self.server.absoluteString + "/__e2e/llm" }

    private func configureAssistant(style: String, base: String, background: Bool = false) {
        app.tabBars.buttons["AI"].tap()
        let setup = app.buttons["去配置"]
        let chip = app.buttons["助手设置"]
        if setup.waitForExistence(timeout: 3) {
            setup.tap()
        } else {
            XCTAssertTrue(chip.waitForExistence(timeout: 5))
            chip.tap()
        }
        let row = app.buttons["assistant.style.\(style)"]
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        let address = app.textFields["assistant.baseURL"]
        XCTAssertTrue(scrollTo(address))
        replaceText(address, with: base)
        let secure = app.secureTextFields["assistant.apiKey"]
        replaceText(secure.exists ? secure : app.textFields["assistant.apiKey"], with: "e2e-key")
        replaceText(app.textFields["assistant.model"], with: "e2e-model")
        if style == "openAIResponses" {
            let toggle = app.switches["assistant.background"]
            XCTAssertTrue(scrollTo(toggle))
            if !toggle.isHittable { app.swipeUp() }
            XCTAssertTrue(toggle.isHittable, "the background switch is clear of the keyboard")
            setSwitch(toggle, on: background)
        }
        resetToolPermissions()
        app.navigationBars.buttons["保存"].tap()
        XCTAssertTrue(chip.waitForExistence(timeout: 5), "the chat is ready")
    }

    /// Every tool back to "ask", so a decision saved by another test cannot leak in.
    private func resetToolPermissions() {
        let permissions = app.buttons["assistant.permissions"]
        XCTAssertTrue(scrollTo(permissions), "the tool permissions row")
        guard !permissions.label.contains("每次询问") else { return }
        permissions.tap()
        let reset = app.buttons["全部恢复为每次询问"]
        XCTAssertTrue(reset.waitForExistence(timeout: 5))
        reset.tap()
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(permissions.waitForExistence(timeout: 5))
    }

    private func ask(_ question: String) {
        let input = app.textViews["assistant.input"].exists ? app.textViews["assistant.input"] : app.textFields["assistant.input"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText(question)
        app.buttons["发送"].tap()
    }

    private func replaceText(_ field: XCUIElement, with text: String) {
        XCTAssertTrue(field.waitForExistence(timeout: 5), "\(field) exists")
        // An element tap scrolls the field clear of the keyboard and focuses it.
        field.tap()
        // A long value scrolls inside the field, so a tap at its end can leave the cursor
        // a few characters short: delete, and repeat while anything is left. The first
        // round always runs, because an empty field reports its placeholder as its value
        // and a stored value can equal the placeholder.
        var current = field.value as? String ?? ""
        for round in 0..<4 {
            if round > 0, current.isEmpty || current == field.placeholderValue { break }
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.99, dy: 0.5)).tap()
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count + 2))
            current = field.value as? String ?? ""
        }
        field.typeText(text)
        if field.elementType == .textField {
            XCTAssertEqual(field.value as? String, text, "the field holds exactly what was typed")
        }
    }

    private func text(containing fragment: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", fragment)).firstMatch
    }

    struct LLMRequest {
        let path: String
        let headers: [String: Any]
        let body: [String: Any]
    }

    private func llmRequests() throws -> [LLMRequest] {
        let data = try fetch(URLRequest(url: URL(string: llmBase + "/log")!))
        let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        return list.map {
            LLMRequest(path: $0["path"] as? String ?? "", headers: $0["headers"] as? [String: Any] ?? [:],
                       body: $0["body"] as? [String: Any] ?? [:])
        }
    }

    // MARK: - Helpers

    private func openTestApp() {
        app.tabBars.buttons["Subs"].tap()
        let subscription = app.staticTexts[Self.testSubscription].firstMatch
        XCTAssertTrue(subscription.waitForExistence(timeout: 10))
        subscription.tap()
        let entry = app.staticTexts["E2E 设置"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
        entry.tap()
        XCTAssertTrue(app.staticTexts["文本数字值"].waitForExistence(timeout: 5))
    }

    private func toast(containing text: String) -> XCUIElement {
        app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    private func scrollTo(_ element: XCUIElement, attempts: Int = 12) -> Bool {
        for _ in 0..<attempts {
            if element.waitForExistence(timeout: 1) { return true }
            app.swipeUp()
        }
        return element.exists
    }

    /// Kept in the result bundle, for what accessibility cannot tell (e.g. selected options).
    private func screenshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    // MARK: Server

    struct Write {
        let path: String
        let body: Any?

        /// `/api/save` bodies, `[{key, val}]`, as a dictionary (a missing val is NSNull).
        var pairs: [String: Any] {
            var result: [String: Any] = [:]
            for entry in body as? [[String: Any]] ?? [] {
                if let key = entry["key"] as? String { result[key] = entry["val"] ?? NSNull() }
            }
            return result
        }
    }

    struct E2EFailure: Error, CustomStringConvertible {
        let message: String
        var description: String { message }
    }

    private func writes() throws -> [Write] {
        let data = try fetch(URLRequest(url: Self.server.appendingPathComponent("__e2e/log")))
        let list = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        return list.map { Write(path: $0["path"] as? String ?? "", body: $0["body"]) }
    }

    private func waitForWrite(timeout: TimeInterval = 15, _ match: (Write) -> Bool) throws -> Write {
        let deadline = Date().addingTimeInterval(timeout)
        repeat {
            if let hit = try writes().last(where: match) { return hit }
            Thread.sleep(forTimeInterval: 0.5)
        } while Date() < deadline
        let seen = (try? writes().map(\.path)) ?? []
        throw E2EFailure(message: "expected write never arrived; writes: \(seen)")
    }

    private func storedValue(_ key: String) throws -> Any? {
        let data = try fetch(URLRequest(url: Self.server.appendingPathComponent("query/data/\(key)")))
        return (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["val"]
    }

    private func storedSubscriptions() throws -> [[String: Any]] {
        let data = try fetch(URLRequest(url: Self.server.appendingPathComponent("query/boxdata")))
        let boxdata = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (boxdata?["usercfgs"] as? [String: Any])?["appsubs"] as? [[String: Any]] ?? []
    }

    @discardableResult
    private func post(_ path: String) throws -> Data {
        var request = URLRequest(url: URL(string: path, relativeTo: Self.server)!)
        request.httpMethod = "POST"
        return try fetch(request)
    }

    private func fetch(_ request: URLRequest) throws -> Data {
        let done = expectation(description: request.url!.path)
        var result: Result<Data, Error> = .failure(URLError(.unknown))
        URLSession.shared.dataTask(with: request) { data, _, error in
            result = error.map { .failure($0) } ?? .success(data ?? Data())
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 15)
        return try result.get()
    }
}
