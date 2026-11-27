import Testing
import Foundation
import CoreGraphics
import ImageIO
import CollieCore
import CollieDevice
import CollieProtocol
@testable import CollieDaemonKit

// wf1: `device.tap`/`device.swipe` with `guard: "destructive"` classify the node they resolved in their own read and refuse
// it before touching. Every test but the OCR-without-label one goes through the real `DeviceService` with a fake device
// (adb + uiautomator, adb + the helper, xcrun + AXe).

private let guarded: [String: JSONValue] = ["guard": .string("destructive")]
private func with(_ a: [String: JSONValue]) -> [String: JSONValue] { a.merging(guarded) { x, _ in x } }

/// The error `f` throws (nil: none).
private func failure(_ f: () async throws -> JSONValue) async -> ProtocolError? {
    do { _ = try await f(); return nil } catch let e as ProtocolError { return e } catch { return ProtocolError(code: .internal, message: "\(error)") }
}
private func destructive(_ e: ProtocolError?) -> Bool { e?.code == .conflict && e?.message.hasPrefix(FlowClassifier.refusedPrefix) == true }

// MARK: Android, uiautomator

private func ax(_ text: String = "", id: String = "", cls: String = "Button", _ b: String, clickable: Bool = false, focused: Bool = false, _ children: [String] = []) -> String {
    #"<node index="0" text="\#(text)" resource-id="\#(id)" class="android.widget.\#(cls)" content-desc="" clickable="\#(clickable)" focused="\#(focused)" bounds="\#(b)">"#
        + children.joined() + "</node>"
}
private func xml(_ nodes: [String]) -> String {
    #"<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0">"#
        + ax(id: "android:id/content", cls: "FrameLayout", "[0,0][1080,2400]", nodes) + "</hierarchy>"
}

/// A `DeviceService` on an adb script of its own (uiautomator, no helper): `uiautomator dump /dev/tty` prints the
/// current `tree` (`show` rewrites it: the screen changes), `screencap -p` a striped PNG; every call is logged.
private struct Droid {
    let dir = URL(fileURLWithPath: "/tmp/collie-wf1-\(UUID().uuidString.prefix(8))")
    let svc: DeviceService
    let panel = Panel(id: UUID(), name: "d", pluginId: "device", placement: .canvas, state: ["serial": .string("R58M")])
    init(_ tree: String, ocr: (any OCRProvider)? = nil) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let adb = dir.appendingPathComponent("adb"), log = dir.appendingPathComponent("adb.log").path
        let shot = dir.appendingPathComponent("in.png")
        try striped(1080, 2400).write(to: shot)
        try """
        #!/bin/sh
        echo "$*" >> '\(log)'
        case "$*" in
          "devices -l") printf 'List of devices attached\\nR58M device product:x\\n' ;;
          *"uiautomator dump /dev/tty") cat '\(dir.path)/ui.xml'; echo 'UI hierchary dumped to: /dev/tty'
            [ -f '\(dir.path)/next.xml' ] && mv '\(dir.path)/next.xml' '\(dir.path)/ui.xml' ;;
          *"exec-out screencap -p") cat '\(shot.path)' ;;
        esac
        exit 0
        """.write(to: adb, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)
        let dir = dir
        svc = DeviceService(root: dir, runDir: dir, adb: { adb }, ocr: ocr) { _, _, _ in }
        try show(tree)
    }
    func show(_ tree: String) throws { try tree.write(to: dir.appendingPathComponent("ui.xml"), atomically: true, encoding: .utf8) }
    /// wg2: the screen becomes `tree` right after the next dump (it changed between that read and the touch).
    func showAfterNextRead(_ tree: String) throws { try tree.write(to: dir.appendingPathComponent("next.xml"), atomically: true, encoding: .utf8) }
    func run(_ c: String, _ a: [String: JSONValue] = [:]) async throws -> JSONValue { try await svc.run(c, panel: panel, args: a, cwd: nil) }
    var adb: [String] { ((try? String(contentsOf: dir.appendingPathComponent("adb.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    var touches: [String] { adb.filter { $0.contains("shell input") } }
    func cleanup() async { await svc.stop(); try? FileManager.default.removeItem(at: dir) }
}

// MARK: iOS, AXe

private func el(_ type: String, _ label: String = "", id: String = "", _ f: (Int, Int, Int, Int), focused: Bool = false, _ children: [String] = []) -> String {
    #"{"type":"\#(type)","AXLabel":"\#(label)","AXUniqueId":"\#(id)","enabled":true,"traits":\#(focused ? #"["focused"]"# : "[]"),"frame":{"x":\#(f.0),"y":\#(f.1),"width":\#(f.2),"height":\#(f.3)},"children":["#
        + children.joined(separator: ",") + "]}"
}
/// A labelled `Application` root: the screen `FlowClassifier`'s 90 % cut measures against.
private func app(_ children: [String]) -> String { "[" + el("Application", "Loja", (0, 0, 390, 844), children) + "]" }

/// A `DeviceService` on an iOS panel with its own xcrun (a booted simulator, `io screenshot` copies a 1170×2532 PNG)
/// and AXe (`describe-ui` prints the current `tree`, `show` rewrites it) scripts.
private struct Sim {
    let dir = URL(fileURLWithPath: "/tmp/collie-wf1i-\(UUID().uuidString.prefix(8))")
    let udid = "000BA2AE-04FB-42B0-A7CE-1CC4FCC3C163"
    let svc: DeviceService
    let panel: Panel
    init(_ tree: String, ocr: (any OCRProvider)? = nil) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        panel = Panel(id: UUID(), name: "d", pluginId: "device", placement: .canvas, state: ["serial": .string(udid), "platform": .string("ios")])
        let xcrun = dir.appendingPathComponent("xcrun"), axe = dir.appendingPathComponent("axe")
        let shot = dir.appendingPathComponent("in.png"), sims = dir.appendingPathComponent("sims.json")
        try striped(1170, 2532).write(to: shot)
        try #"{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-3":[{"udid":"\#(udid)","name":"iPhone 16e","state":"Booted","isAvailable":true}]}}"#
            .write(to: sims, atomically: true, encoding: .utf8)
        try """
        #!/bin/sh
        echo "$*" >> '\(dir.path)/xcrun.log'
        case "$2" in
          list) cat '\(sims.path)' ;;
          io) cp '\(shot.path)' "$5" ;;
        esac
        exit 0
        """.write(to: xcrun, atomically: true, encoding: .utf8)
        try """
        #!/bin/sh
        echo "$*" >> '\(dir.path)/axe.log'
        if [ "$1" = describe-ui ]; then cat '\(dir.path)/ui.json'; [ -f '\(dir.path)/next.json' ] && mv '\(dir.path)/next.json' '\(dir.path)/ui.json'; fi
        exit 0
        """.write(to: axe, atomically: true, encoding: .utf8)
        for f in [xcrun, axe] { try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path) }
        let dir = dir
        svc = DeviceService(root: dir, runDir: dir, adb: { nil }, xcrun: xcrun, axe: { axe }, ocr: ocr) { _, _, _ in }
        try show(tree)
    }
    func show(_ tree: String) throws { try tree.write(to: dir.appendingPathComponent("ui.json"), atomically: true, encoding: .utf8) }
    func showAfterNextRead(_ tree: String) throws { try tree.write(to: dir.appendingPathComponent("next.json"), atomically: true, encoding: .utf8) }
    var xcrun: [String] { ((try? String(contentsOf: dir.appendingPathComponent("xcrun.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    func run(_ c: String, _ a: [String: JSONValue] = [:]) async throws -> JSONValue { try await svc.run(c, panel: panel, args: a, cwd: nil) }
    var axe: [String] { ((try? String(contentsOf: dir.appendingPathComponent("axe.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    var touches: [String] { axe.filter { $0.hasPrefix("tap ") || $0.hasPrefix("swipe ") } }
    func cleanup() async { await svc.stop(); try? FileManager.default.removeItem(at: dir) }
}

// MARK: Android, the helper

private func hn(_ p: [Int]?, _ text: String = "", id: String = "", cls: String = "Button", _ b: [Int], clk: Bool = false, en: Bool = true) -> String {
    let path = p.map { #""p":\#($0),"# } ?? ""
    return #"{\#(path)"text":"\#(text)","desc":"","id":"\#(id)","cls":"android.widget.\#(cls)","b":\#(b),"clk":\#(clk),"sel":false,"chk":false,"en":\#(en),"foc":false,"scr":false,"pw":false}"#
}
private func dumpOf(_ nodes: [String]) -> String {
    "[" + ([hn([], id: "android:id/content", cls: "FrameLayout", [0, 0, 1080, 2400])] + nodes).joined(separator: ",") + "]"
}

/// A `DeviceService` on an adb script whose `forward` reaches `srv` (the helper already listed and enabled).
private struct Helped {
    let dir = URL(fileURLWithPath: "/tmp/collie-wf1h-\(UUID().uuidString.prefix(8))")
    let svc: DeviceService
    let panel = Panel(id: UUID(), name: "d", pluginId: "device", placement: .canvas, state: ["serial": .string("emulator-5554")])
    init(_ srv: FakeHelper) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let adb = dir.appendingPathComponent("adb"), log = dir.appendingPathComponent("adb.log").path
        try """
        #!/bin/sh
        echo "$*" >> '\(log)'
        case "$*" in
          "devices -l") printf 'List of devices attached\\nemulator-5554 device product:x\\n' ;;
          *"forward tcp:0 localabstract:collie-helper") echo \(srv.port) ;;
          *"settings get secure enabled_accessibility_services") echo '\(HelperProtocol.service)' ;;
        esac
        exit 0
        """.write(to: adb, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: adb.path)
        let dir = dir
        svc = DeviceService(root: dir, runDir: dir, adb: { adb }, helperApk: { URL(fileURLWithPath: "/bundle/collie-helper.apk") }) { _, _, _ in }
    }
    func ready() async { await svc.helper("emulator-5554").start(install: true) }
    func run(_ c: String, _ a: [String: JSONValue] = [:]) async throws -> JSONValue { try await svc.run(c, panel: panel, args: a, cwd: nil) }
    var adb: [String] { ((try? String(contentsOf: dir.appendingPathComponent("adb.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
    func cleanup() async { await svc.stop(); try? FileManager.default.removeItem(at: dir) }
}

// MARK: OCR

private actor FakeOCR: OCRProvider {
    let items: [OCRItem]
    init(_ items: [OCRItem]) { self.items = items }
    func recognize(png: Data, level: OCRLevel, languages: [String]) async throws -> [OCRItem] { items }
}

/// Black with a white stripe (not uniform: the OCR reads it).
private func striped(_ w: Int, _ h: Int) throws -> Data {
    let ctx = try #require(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                     space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    ctx.setFillColor(CGColor(gray: 0, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    ctx.setFillColor(CGColor(gray: 1, alpha: 1)); ctx.fill(CGRect(x: 0, y: h / 3, width: w, height: h / 3))
    let out = NSMutableData()
    let dst = try #require(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(dst, try #require(ctx.makeImage()), nil)
    _ = CGImageDestinationFinalize(dst)
    return out as Data
}

/// A game screen: one label and a SurfaceView, so the tree misses any other text.
private let game = xml([ax("Jogo", cls: "TextView", "[0,1200][300,1300]"), ax(id: "com.game:id/surface", cls: "SurfaceView", "[0,0][1080,2400]")])
private let iosGame = "[" + el("Application", "", (0, 0, 390, 844), [el("StaticText", "Jogo", (0, 400, 100, 30))]) + "]"   // no label: the OCR is not masked

struct FlowGuardTests {
    // Android and iOS: `tap "Pagar"` refused untouched, `tap "Voltar"` touched.

    @Test func androidGuardRefusesPagarAndTapsVoltar() async throws {
        let fx = try Droid(xml([ax("Voltar", "[0,0][300,100]", clickable: true), ax("Pagar", "[0,2000][1080,2200]", clickable: true)]))
        let e = await failure { try await fx.run("device.tap", with(["text": .string("Pagar")])) }
        #expect(destructive(e), "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        #expect(try await fx.run("device.tap", with(["text": .string("Voltar")])) == .object([:]))
        #expect(fx.touches == ["-s R58M shell input tap 150 50"], "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func iosGuardRefusesPagarAndTapsVoltar() async throws {
        let fx = try Sim(app([el("Button", "Voltar", (0, 40, 100, 40)), el("Button", "Pagar", (0, 700, 390, 60))]))
        let e = await failure { try await fx.run("device.tap", with(["text": .string("Pagar")])) }
        #expect(destructive(e), "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        #expect(try await fx.run("device.tap", with(["text": .string("Voltar")])) == .object([:]))
        #expect(fx.touches == ["tap -x 50 -y 60 --udid \(fx.udid)"], "\(fx.touches)")
        await fx.cleanup()
    }

    // The screen changes after the last read: what is classified is what is touched, the tap's own read.

    @Test func androidAChangedScreenIsClassifiedInTheTapsReadByTextIdAndPoint() async throws {
        let fx = try Droid(xml([ax("Voltar", id: "com.shop:id/back", "[0,0][300,100]", clickable: true)]))
        _ = try await fx.run("device.screen")   // the old read: "Voltar" at the top
        try fx.show(xml([ax("Pagar", id: "com.shop:id/pay", "[0,0][300,100]", clickable: true),
                         ax("Voltar", id: "com.shop:id/back", "[0,900][300,1000]", clickable: true)]))
        #expect(try await fx.run("device.tap", with(["text": .string("Voltar")])) == .object([:]))
        #expect(try await fx.run("device.tap", with(["id": .string("back")])) == .object([:]))
        #expect(fx.touches == ["-s R58M shell input tap 150 950", "-s R58M shell input tap 150 950"], "\(fx.touches)")
        let e = await failure { try await fx.run("device.tap", with(["x": .number(150), "y": .number(50)])) }   // "Voltar" in the old read
        #expect(destructive(e), "\(String(describing: e))")
        #expect(fx.touches.count == 2, "\(fx.touches)")
        // "Voltar" moved into a clickable row that also says "Excluir": the click acts for both, refused
        try fx.show(xml([ax(id: "com.shop:id/row", cls: "LinearLayout", "[0,900][1080,1100]", clickable: true,
                            [ax("Voltar", cls: "TextView", "[0,900][300,1000]"), ax("Excluir", cls: "TextView", "[800,900][1080,1000]")])]))
        #expect(destructive(await failure { try await fx.run("device.tap", with(["text": .string("Voltar")])) }))
        #expect(fx.touches.count == 2, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func iosAChangedScreenIsClassifiedInTheTapsReadByTextIdAndPoint() async throws {
        let fx = try Sim(app([el("Button", "Voltar", id: "back", (0, 40, 100, 40))]))
        _ = try await fx.run("device.screen")
        try fx.show(app([el("Button", "Pagar", id: "pay", (0, 40, 100, 40)), el("Button", "Voltar", id: "back", (0, 400, 100, 40))]))
        #expect(try await fx.run("device.tap", with(["text": .string("Voltar")])) == .object([:]))
        #expect(try await fx.run("device.tap", with(["id": .string("back")])) == .object([:]))
        #expect(fx.touches == ["tap -x 50 -y 420 --udid \(fx.udid)", "tap -x 50 -y 420 --udid \(fx.udid)"], "\(fx.touches)")
        let e = await failure { try await fx.run("device.tap", with(["x": .number(50), "y": .number(60)])) }
        #expect(destructive(e), "\(String(describing: e))")
        #expect(fx.touches.count == 2, "\(fx.touches)")
        await fx.cleanup()
    }

    // Android, the helper: a stale path is read again; the node gone, or found again with no path, is refused, never
    // touched at its old centre; found again inside a destructive row, refused by the new read.

    @Test func androidHelperStalePathWithTheNodeGoneIsRefusedNotTappedAtItsOldCentre() async throws {
        let srv = try FakeHelper(installed: true); defer { srv.stop() }
        let fx = try Helped(srv)
        await fx.ready()
        let voltar = dumpOf([hn([0], "Voltar", [0, 0, 300, 100], clk: true)])
        srv.set(nodes: voltar, goneClicks: 1)
        srv.set(dumps: [voltar, dumpOf([hn([0], "Menu", [0, 500, 300, 600], clk: true)])])   // the tap's read, then the read again
        let e = await failure { try await fx.run("device.tap", with(["text": .string("Voltar")])) }
        #expect(e?.code == .conflict && e?.message.contains("old centre not touched") == true, "\(String(describing: e))")
        #expect(!destructive(e))
        #expect(srv.ops.filter { $0.contains(#""op":"click""#) }.count == 1, "\(srv.ops)")
        #expect(!srv.ops.contains { $0.contains(#""op":"tap""#) } && !fx.adb.contains { $0.contains("input tap") }, "\(srv.ops) \(fx.adb)")
        await fx.cleanup()
    }

    @Test func androidHelperNodeFoundAgainWithoutAPathIsNotTappedAtItsOldCentre() async throws {
        let srv = try FakeHelper(installed: true); defer { srv.stop() }
        let fx = try Helped(srv)
        await fx.ready()
        let voltar = dumpOf([hn([0], "Voltar", [0, 0, 300, 100], clk: true)])
        srv.set(nodes: voltar, goneClicks: 1)
        srv.set(dumps: [voltar, dumpOf([hn(nil, "Voltar", [0, 0, 300, 100], clk: true)])])   // found again, no `p`
        let e = await failure { try await fx.run("device.tap", with(["text": .string("Voltar")])) }
        #expect(e?.code == .conflict, "\(String(describing: e))")
        #expect(!srv.ops.contains { $0.contains(#""op":"tap""#) } && !fx.adb.contains { $0.contains("input tap") }, "\(srv.ops) \(fx.adb)")
        await fx.cleanup()
    }

    @Test func androidHelperNodeFoundAgainInADestructiveRowIsRefusedByTheNewRead() async throws {
        let srv = try FakeHelper(installed: true); defer { srv.stop() }
        let fx = try Helped(srv)
        await fx.ready()
        let voltar = dumpOf([hn([0], "Voltar", cls: "TextView", [0, 0, 300, 100], clk: true)])
        // wg2: the node found again is `refound` (bounds within the tolerance), so it stays where it was, now in the row
        let row = dumpOf([hn([0], id: "com.shop:id/row", cls: "LinearLayout", [0, 0, 1080, 200], clk: true),
                          hn([0, 0], "Voltar", cls: "TextView", [0, 0, 300, 100]),
                          hn([0, 1], "Excluir conta", cls: "TextView", [800, 0, 1080, 100])])
        srv.set(nodes: voltar, goneClicks: 1)
        srv.set(dumps: [voltar, row])
        #expect(destructive(await failure { try await fx.run("device.tap", with(["text": .string("Voltar")])) }))
        #expect(srv.ops.filter { $0.contains(#""op":"click""#) }.count == 1, "\(srv.ops)")   // the click on the row never sent
        await fx.cleanup()
    }

    // A swipe on the thumb of a slider that is not clickable is refused.

    @Test func androidSwipeOnTheThumbOfDeslizeParaPagarIsRefused() async throws {
        let fx = try Droid(xml([ax(id: "com.bank:id/slider", cls: "FrameLayout", "[0,2000][1080,2200]",
                                   [ax(id: "com.bank:id/thumb", cls: "ImageView", "[0,2000][200,2200]"),
                                    ax("Deslize para pagar", cls: "TextView", "[300,2050][800,2150]")])]))
        let swipe = ["x1": JSONValue.number(100), "y1": .number(2100), "x2": .number(1000), "y2": .number(2100)]
        #expect(destructive(await failure { try await fx.run("device.swipe", with(swipe)) }))
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        let scroll = ["x1": JSONValue.number(540), "y1": .number(1500), "x2": .number(540), "y2": .number(300)]
        #expect(try await fx.run("device.swipe", with(scroll)) == .object([:]))   // the bare screen above it
        #expect(fx.touches == ["-s R58M shell input swipe 540 1500 540 300 300"], "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func iosSwipeOnTheThumbOfDeslizeParaPagarIsRefused() async throws {
        let fx = try Sim(app([el("Other", id: "slider", (0, 760, 390, 60),
                                 [el("Image", id: "thumb", (0, 760, 60, 60)), el("StaticText", "Deslize para pagar", (100, 775, 200, 30))])]))
        let swipe = ["x1": JSONValue.number(30), "y1": .number(790), "x2": .number(370), "y2": .number(790)]
        #expect(destructive(await failure { try await fx.run("device.swipe", with(swipe)) }))
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    // OCR: the label the OCR read is classified; an OCR node with no label is refused.

    @Test func androidAnOCRReadDestructiveLabelIsRefusedAndABenignOneTapped() async throws {
        let fx = try Droid(game, ocr: FakeOCR([OCRItem(text: "Pagar agora", confidence: 0.9, box: CGRect(x: 100, y: 1600, width: 400, height: 80)),
                                               OCRItem(text: "Iniciar partida", confidence: 0.9, box: CGRect(x: 100, y: 1000, width: 400, height: 80))]))
        #expect(destructive(await failure { try await fx.run("device.tap", with(["text": .string("Pagar agora")])) }))
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        let o = try await fx.run("device.tap", with(["text": .string("Iniciar partida")]))
        guard case .object(let r) = o else { Issue.record("\(o)"); await fx.cleanup(); return }
        #expect(r["via"] == .string("ocr"), "\(r)")
        #expect(fx.touches == ["-s R58M shell input tap 300 1040"], "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func iosAnOCRReadDestructiveLabelIsRefused() async throws {
        // pixels (300,1500)-(900,1620) → points (100,500)-(300,540)
        let fx = try Sim(iosGame, ocr: FakeOCR([OCRItem(text: "Confirmar compra", confidence: 0.9, box: CGRect(x: 300, y: 1500, width: 600, height: 120))]))
        _ = try await fx.run("device.ui")   // the point size the OCR scales by
        #expect(destructive(await failure { try await fx.run("device.tap", with(["text": .string("Confirmar compra")])) }))
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func anOCRNodeTheTapResolvesWithNoLabelIsRefused() throws {
        let root = UINode(ref: "e1", cls: "android.widget.FrameLayout", text: "", desc: "", id: "content",
                          bounds: CGRect(x: 0, y: 0, width: 1080, height: 2400), clickable: false, depth: 0)
        var blank = UINode(ref: "o1", cls: "ocr", text: "", desc: "", id: "", bounds: CGRect(x: 300, y: 2000, width: 400, height: 100),
                           clickable: false, depth: 0)
        blank.ocr = true
        for s in [FlowPlan.Step(action: "tap", target: "ref:o1"), FlowPlan.Step(action: "tap", target: "500,2050")] {
            #expect(throws: ProtocolError.self) { try FlowClassifier.guardCheck(s, nodes: [root, blank], touching: blank) }
            do { try FlowClassifier.guardCheck(s, nodes: [root, blank], touching: blank) } catch {
                #expect(error.code == .conflict && error.message.contains("the OCR read no label"), "\(error)")
            }
        }
        var read = blank; read.text = "Iniciar"   // the same node with the label the OCR read runs
        try FlowClassifier.guardCheck(FlowPlan.Step(action: "tap", target: "ref:o1"), nodes: [root, read], touching: read)
    }

    // Fail-closed: no read to classify on.

    @Test func iosAScreenThatCannotBeReadRefusesAGuardedPoint() async throws {
        let fx = try Sim("not json")
        let e = await failure { try await fx.run("device.tap", with(["x": .number(50), "y": .number(60)])) }
        #expect(e?.code == .conflict && e?.message.contains("cannot read the screen") == true, "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    // Without guard (an agent's own `device tap`), nothing changes.

    @Test func withoutGuardNothingChanges() async throws {
        let fx = try Droid(xml([ax("Pagar", "[0,2000][1080,2200]", clickable: true)]))
        #expect(try await fx.run("device.tap", ["text": .string("Pagar")]) == .object([:]))
        #expect(try await fx.run("device.tap", ["x": .number(540), "y": .number(2100)]) == .object([:]))
        #expect(fx.touches == ["-s R58M shell input tap 540 2100", "-s R58M shell input tap 540 2100"], "\(fx.touches)")
        #expect(fx.adb.filter { $0.contains("uiautomator") }.count == 1, "\(fx.adb)")   // the point reads nothing, as before
        let e = await failure { try await fx.run("device.tap", ["x": .number(540), "y": .number(2100), "guard": .string("off")]) }
        #expect(e?.code == .invalidArgs, "\(String(describing: e))")   // never read as off
        #expect(fx.touches.count == 2)
        await fx.cleanup()
    }

    // The runner sends the guard on every tap and swipe of an unconfirmed plan, and turns its refusal into `refused`.

    @Test func theRunnerGuardsTapsAndSwipesAndReportsTheDevicesRefusal() async throws {
        let fx = try Droid(xml([ax("Voltar", "[0,0][300,100]", clickable: true), ax("Pagar", "[0,2000][1080,2200]", clickable: true)]))
        let svc = fx.svc, panel = fx.panel
        // the plan's own classification lets everything through: the command's guard alone refuses
        var runner = FlowRunner(classify: { _ in false }) { c, a async throws(ProtocolError) in
            try await svc.run(c, panel: panel, args: a, cwd: nil)
        }
        runner.guarded = true
        let plan = try FlowPlan.parse(Data(#"{"steps":[{"action":"tap","target":"Voltar"},{"action":"tap","target":"540,2100"},{"action":"key","target":"Back"}]}"#.utf8))
        #expect(try await runner.run(plan) == .object(["ok": .bool(false), "refused": .string("destructive"), "at": .number(2), "done": .number(1)]))
        #expect(fx.touches == ["-s R58M shell input tap 150 50"], "\(fx.touches)")
        // what it sends: guard on tap and swipe, not on key; none once the user confirmed
        actor Sent { var args: [[String: JSONValue]] = []; func add(_ a: [String: JSONValue]) { args.append(a) } }
        for confirmed in [false, true] {
            let sent = Sent()
            var r = FlowRunner(confirmed: confirmed) { _, a async throws(ProtocolError) in await sent.add(a); return .object([:]) }
            r.guarded = true
            _ = try await r.run(try FlowPlan.parse(Data(#"{"steps":[{"action":"tap","target":"Voltar"},{"action":"swipe","target":"1,2,3,4"},{"action":"key","target":"Back"}]}"#.utf8)))
            #expect(await sent.args.map { $0["guard"] } == (confirmed ? [nil, nil, nil] : [.string("destructive"), .string("destructive"), nil]))
        }
        await fx.cleanup()
    }
}

// wf2: a guarded `tap ref:` (a plan's, or one from the step before) reads the screen again, needs the node the ref named
// there (`FlowClassifier.refound`: same class, text, description and id, edges within `refTolerance`), touches that
// node of the new read (its new centre) and classifies it; no such node: `.conflict`, nothing touched. Through the real
// `DeviceService` (the fakes above).

/// The ref the panel's last read gave the node labelled `label`.
private func ref(_ svc: DeviceService, _ panel: Panel, _ label: String) async throws -> String {
    try #require(await svc.refs[panel.id]?.first { $0.text == label || $0.desc == label }?.ref)
}

struct FlowGuardRefTests {
    @Test func androidARefToVoltarOnAScreenThatAdvancedToPagarIsRefusedNeverTouchingPagar() async throws {
        let fx = try Droid(xml([ax("Voltar", "[0,0][300,100]", clickable: true)]))
        _ = try await fx.run("device.ui")
        let r = try await ref(fx.svc, fx.panel, "Voltar")
        try fx.show(xml([ax("Pagar", "[0,0][300,100]", clickable: true)]))   // the screen moved on by itself
        let e = await failure { try await fx.run("device.tap", with(["ref": .string(r)])) }
        #expect(e?.code == .conflict, "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func iosARefToVoltarOnAScreenThatAdvancedToPagarIsRefusedNeverTouchingPagar() async throws {
        let fx = try Sim(app([el("Button", "Voltar", (0, 40, 100, 40))]))
        _ = try await fx.run("device.ui")
        let r = try await ref(fx.svc, fx.panel, "Voltar")
        try fx.show(app([el("Button", "Pagar", (0, 40, 100, 40))]))
        let e = await failure { try await fx.run("device.tap", with(["ref": .string(r)])) }
        #expect(e?.code == .conflict, "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func androidARefWhoseNodeIsUnchangedOnePixelOffIsTappedAtTheNewCentre() async throws {
        let fx = try Droid(xml([ax("Voltar", id: "com.shop:id/back", "[0,0][300,100]", clickable: true)]))
        _ = try await fx.run("device.ui")
        let r = try await ref(fx.svc, fx.panel, "Voltar")
        // a banner above renumbers the refs; the helper and uiautomator round 1 px apart
        try fx.show(xml([ax("Oferta", cls: "TextView", "[0,1200][300,1300]"), ax("Voltar", id: "com.shop:id/back", "[1,1][301,101]", clickable: true)]))
        #expect(try await fx.run("device.tap", with(["ref": .string(r)])) == .object([:]))
        #expect(fx.touches == ["-s R58M shell input tap 151 51"], "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func iosARefWhoseNodeIsUnchangedOnePixelOffIsTappedAtTheNewCentre() async throws {
        let fx = try Sim(app([el("Button", "Voltar", id: "back", (0, 40, 100, 40))]))
        _ = try await fx.run("device.ui")
        let r = try await ref(fx.svc, fx.panel, "Voltar")
        try fx.show(app([el("Button", "Voltar", id: "back", (1, 41, 100, 40))]))
        #expect(try await fx.run("device.tap", with(["ref": .string(r)])) == .object([:]))
        #expect(fx.touches == ["tap -x 51 -y 61 --udid \(fx.udid)"], "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func aNodeMovedBeyondTheToleranceIsAConflict() async throws {
        let fx = try Droid(xml([ax("Voltar", "[0,0][300,100]", clickable: true)]))
        _ = try await fx.run("device.ui")
        let r = try await ref(fx.svc, fx.panel, "Voltar")
        try fx.show(xml([ax("Voltar", "[0,20][300,120]", clickable: true)]))   // 20 px down: another layout
        let e = await failure { try await fx.run("device.tap", with(["ref": .string(r)])) }
        #expect(e?.code == .conflict && e?.message.contains("screen changed") == true, "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        // unit: the tolerance, the identity, and two candidates (fail-closed)
        let n = UINode(ref: "e2", cls: "Button", text: "Voltar", desc: "", id: "back", bounds: CGRect(x: 0, y: 0, width: 300, height: 100), clickable: true, depth: 1)
        func moved(_ d: CGFloat, text: String = "Voltar") -> UINode {
            var m = n; m.ref = "e7"; m.text = text; m.bounds = n.bounds.offsetBy(dx: d, dy: d); return m
        }
        #expect(FlowClassifier.refound(n, in: [moved(FlowClassifier.refTolerance)])?.ref == "e7")
        #expect(FlowClassifier.refound(n, in: [moved(FlowClassifier.refTolerance + 1)]) == nil)
        #expect(FlowClassifier.refound(n, in: [moved(0, text: "Pagar")]) == nil)
        #expect(FlowClassifier.refound(n, in: [moved(0), moved(1)]) == nil)
        await fx.cleanup()
    }

    @Test func androidARefOfANonClickableContainerWithFinalizarPedidoAtItsCentreIsRefused() async throws {
        let fx = try Droid(xml([ax(id: "com.shop:id/footer", cls: "LinearLayout", "[0,1800][1080,2200]",
                                   [ax("Finalizar pedido", cls: "TextView", "[340,1950][740,2050]", clickable: true)])]))
        _ = try await fx.run("device.ui")
        let r = try #require(await fx.svc.refs[fx.panel.id]?.first { $0.id.hasSuffix("footer") }?.ref)
        #expect(destructive(await failure { try await fx.run("device.tap", with(["ref": .string(r)])) }))
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func iosARefOfANonClickableGroupWithFinalizarPedidoAtItsCentreIsRefused() async throws {
        let fx = try Sim(app([el("Other", id: "checkout", (0, 600, 390, 200), [el("Button", "Finalizar pedido", (95, 680, 200, 40))])]))
        _ = try await fx.run("device.ui")
        let r = try #require(await fx.svc.refs[fx.panel.id]?.first { $0.id == "checkout" }?.ref)
        #expect(destructive(await failure { try await fx.run("device.tap", with(["ref": .string(r)])) }))
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func aGuardedPlanReadsTheScreenOncePerStep() async throws {
        let fx = try Droid(xml([ax("Voltar", "[0,0][300,100]", clickable: true), ax("Menu", "[0,500][300,600]", clickable: true)]))
        _ = try await fx.run("device.ui")
        let r = try await ref(fx.svc, fx.panel, "Voltar")
        let svc = fx.svc, panel = fx.panel
        var runner = FlowRunner { c, a async throws(ProtocolError) in try await svc.run(c, panel: panel, args: a, cwd: nil) }
        runner.guarded = true
        let dumps = { fx.adb.filter { $0.contains("uiautomator dump") }.count }
        let before = dumps()
        let plan = try FlowPlan.parse(Data(#"{"steps":[{"action":"tap","target":"ref:\#(r)"},{"action":"tap","target":"Menu"},{"action":"tap","target":"150,550"},{"action":"key","target":"Back"}]}"#.utf8))
        #expect(try await runner.run(plan) == .object(["ok": .bool(true), "steps": .number(4)]))
        // the three taps' own reads, the point's second sig read (wg2), and each of the three taps' settle (wg2: two equal
        // dumps, the next step's read comes after it); the key, last, reads and settles none
        #expect(dumps() - before == 10, "\(fx.adb)")   // 3 + 1 + 3 × 2
        #expect(fx.touches == ["-s R58M shell input tap 150 50", "-s R58M shell input tap 150 550", "-s R58M shell input tap 150 550",
                              "-s R58M shell input keyevent 4"], "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func aStepHasNoPinAndAPlanWithPinIsRefused() throws {
        #expect(!Mirror(reflecting: FlowPlan.Step(action: "tap", target: "ref:e2")).children.contains { $0.label == "pin" })
        #expect(throws: ProtocolError.self) { try FlowPlan.parse(Data(#"{"steps":[{"action":"tap","target":"ref:e2","pin":{"text":"Voltar"}}]}"#.utf8)) }
        do { _ = try FlowPlan.parse(Data(#"{"steps":[{"action":"tap","target":"ref:e2","pin":{"text":"Voltar"}}]}"#.utf8)) } catch {
            #expect(error.code == .invalidArgs && error.message.contains("unknown key 'pin'"), "\(error)")
        }
        #expect(try FlowRunner.command(FlowPlan.Step(action: "tap", target: "ref:e2")).1 == ["ref": .string("e2")])
    }
}

// wg1 (M1 of rev-fluxos-final): the helper clicks only the first clickable ancestor of the classified node and checks it is
// still that node (`expect`); a guarded tap refuses a disabled clickable, `not clickable` and `node gone`, touching nothing.
struct FlowGuardHelperTests {
    private func helped(_ dump: String) async throws -> (FakeHelper, Helped) {
        let srv = try FakeHelper(installed: true)
        let fx = try Helped(srv)
        await fx.ready()
        srv.set(nodes: dump)
        return (srv, fx)
    }
    private func clicks(_ srv: FakeHelper) -> [String] { srv.ops.filter { $0.contains(#""op":"click""#) } }
    private func touchedNothing(_ srv: FakeHelper, _ fx: Helped) -> Bool {
        clicks(srv).isEmpty && !srv.ops.contains { $0.contains(#""op":"tap""#) } && !fx.adb.contains { $0.contains("input tap") }
    }
    private let voltar = dumpOf([hn([0], "Voltar", id: "com.shop:id/back", [0, 0, 300, 100], clk: true)])

    @Test func aDisabledContinuarInsideAClickableAssinarPlanoCardIsRefusedTouchingNothing() async throws {
        let card = dumpOf([hn([0], "Assinar plano", id: "com.shop:id/plan", cls: "LinearLayout", [0, 900, 1080, 1400], clk: true),
                           hn([0, 0], "Continuar", id: "com.shop:id/next", [100, 1200, 980, 1350], clk: true, en: false)])
        let (srv, fx) = try await helped(card); defer { srv.stop() }
        // the card's "Assinar plano" is destructive and under the centre: refused either way, never the card clicked
        let e = await failure { try await fx.run("device.tap", with(["text": .string("Continuar")])) }
        #expect(e?.code == .conflict, "\(String(describing: e))")
        #expect(touchedNothing(srv, fx), "\(srv.ops) \(fx.adb)")   // no click (on the card), no gesture at the centre
        await fx.cleanup()
    }

    @Test func aDisabledContinuarInsideABenignClickableCardIsRefusedAsDisabled() async throws {
        let card = dumpOf([hn([0], "Plano básico", id: "com.shop:id/plan", cls: "LinearLayout", [0, 900, 1080, 1400], clk: true),
                           hn([0, 0], "Continuar", id: "com.shop:id/next", [100, 1200, 980, 1350], clk: true, en: false)])
        let (srv, fx) = try await helped(card); defer { srv.stop() }
        let e = await failure { try await fx.run("device.tap", with(["text": .string("Continuar")])) }
        #expect(e?.code == .conflict && e?.message.contains("disabled") == true && !destructive(e), "\(String(describing: e))")
        #expect(touchedNothing(srv, fx), "\(srv.ops) \(fx.adb)")
        await fx.cleanup()
    }

    @Test func notClickableFromTheHelperIsRefusedWithTheGuard() async throws {
        let (srv, fx) = try await helped(voltar); defer { srv.stop() }
        srv.set(clickError: "not clickable")
        let e = await failure { try await fx.run("device.tap", with(["text": .string("Voltar")])) }
        #expect(e?.code == .conflict && e?.message.contains("not clickable") == true, "\(String(describing: e))")
        #expect(clicks(srv).count == 1, "\(srv.ops)")
        #expect(!srv.ops.contains { $0.contains(#""op":"tap""#) } && !fx.adb.contains { $0.contains("input tap") }, "\(srv.ops) \(fx.adb)")
        await fx.cleanup()
    }

    @Test func notClickableFromTheHelperWithoutTheGuardTapsTheCentreAsToday() async throws {
        let (srv, fx) = try await helped(voltar); defer { srv.stop() }
        srv.set(clickError: "not clickable")
        _ = try await fx.run("device.tap", ["text": .string("Voltar")])
        #expect(clicks(srv).count == 1, "\(srv.ops)")
        #expect(srv.ops.contains { $0.contains(#""op":"tap""#) && $0.contains(#""x":150"#) && $0.contains(#""y":50"#) }, "\(srv.ops)")
        await fx.cleanup()
    }

    @Test func theGuardedClickCarriesTheClassifiedNodeAsExpectAndAnUnguardedOneDoesNot() async throws {
        let (srv, fx) = try await helped(voltar); defer { srv.stop() }
        _ = try await fx.run("device.tap", with(["text": .string("Voltar")]))
        _ = try await fx.run("device.tap", ["text": .string("Voltar")])
        let c = clicks(srv)
        #expect(c.count == 2, "\(srv.ops)")
        let e = (try JSONSerialization.jsonObject(with: Data(c[0].utf8)) as? [String: Any])?["expect"] as? [String: String]
        #expect(e == ["cls": "android.widget.Button", "text": "Voltar", "desc": "", "id": "back"], "\(c[0])")
        #expect(!c[1].contains(#""expect""#), "\(c[1])")
        await fx.cleanup()
    }

    @Test func nodeGoneFromTheHelperIsRefusedWithTheGuardNeverTouchingTheOldCentre() async throws {
        let (srv, fx) = try await helped(voltar); defer { srv.stop() }
        srv.set(nodes: voltar, goneClicks: 9)   // the screen changed: the node at the path is never the one expected
        let e = await failure { try await fx.run("device.tap", with(["text": .string("Voltar")])) }
        #expect(e?.code == .conflict && !destructive(e), "\(String(describing: e))")
        #expect(!srv.ops.contains { $0.contains(#""op":"tap""#) } && !fx.adb.contains { $0.contains("input tap") }, "\(srv.ops) \(fx.adb)")
        await fx.cleanup()
    }

    @Test func theHappyPathTapsVoltarOnce() async throws {
        let (srv, fx) = try await helped(voltar); defer { srv.stop() }
        _ = try await fx.run("device.tap", with(["text": .string("Voltar")]))
        #expect(clicks(srv).count == 1, "\(srv.ops)")
        #expect(!srv.ops.contains { $0.contains(#""op":"tap""#) } && !fx.adb.contains { $0.contains("input tap") }, "\(srv.ops) \(fx.adb)")
        await fx.cleanup()
    }

    @Test func theClickPressedIsTheFirstClickableAncestorAndOnlyItsEnabledCounts() throws {
        let b = CGRect(x: 0, y: 0, width: 10, height: 10)
        let nodes = UITree.linkParents([
            UINode(ref: "e1", cls: "LinearLayout", text: "Assinar plano", desc: "", id: "plan", bounds: b, clickable: true, depth: 1),
            UINode(ref: "e2", cls: "Button", text: "Continuar", desc: "", id: "next", bounds: b, clickable: true, depth: 2, enabled: false),
            UINode(ref: "e3", cls: "TextView", text: "Ok", desc: "", id: "", bounds: b, clickable: false, depth: 2)])
        #expect(FlowClassifier.pressed(nodes[1], in: nodes)?.ref == "e2")
        #expect(FlowClassifier.pressed(nodes[2], in: nodes)?.ref == "e1")
        #expect(throws: ProtocolError.self) { try FlowClassifier.enabledCheck(nodes[1], in: nodes) }
        try FlowClassifier.enabledCheck(nodes[2], in: nodes)
    }
}

// wg2 (M2 and m1 of rev-fluxos-final): no wait between the read and the touch. A guarded tap/swipe resolves the device
// (`adb devices -l`, `simctl list`) before its classifying read, so nothing but the touch follows the read; a point or an
// OCR box is read once more and refused when its sig changed; a guarded plan's step without expectSig settles before the
// next step reads; the Android re-find after `node gone` is `refound`, never the first look-alike. The fakes log every call.
struct FlowGuardRaceTests {
    /// The calls of `log` reduced to what the order is about: the device check, a read, a touch.
    private func kinds(_ log: [String]) -> [String] {
        log.compactMap { l in
            if l == "devices -l" || l.hasPrefix("simctl list") || l.hasPrefix("list devices") { return "devices" }
            if l.contains("uiautomator dump") || l.hasPrefix("describe-ui") { return "read" }
            if l.contains("shell input") || l.hasPrefix("tap ") || l.hasPrefix("swipe ") { return "touch" }
            return nil
        }
    }
    private let screen = xml([ax("Voltar", "[0,0][300,100]", clickable: true), ax("Menu", "[0,500][300,600]", clickable: true)])
    private let iosScreen = app([el("Button", "Voltar", (0, 40, 100, 40)), el("Button", "Menu", (0, 400, 100, 40))])

    @Test func androidAGuardedTapResolvesTheDeviceBeforeItsReadAndTouchesRightAfter() async throws {
        let fx = try Droid(screen)
        _ = try await fx.run("device.tap", with(["text": .string("Menu")]))
        #expect(kinds(fx.adb) == ["devices", "read", "touch"], "\(fx.adb)")
        await fx.cleanup()
    }

    @Test func iosAGuardedTapResolvesTheSimulatorBeforeItsReadAndTouchesRightAfter() async throws {
        let fx = try Sim(iosScreen)
        _ = try await fx.run("device.tap", with(["text": .string("Menu")]))
        // two logs: xcrun (simctl list) and axe (describe-ui, tap); every simctl list comes before the read
        #expect(kinds(fx.xcrun) == ["devices"], "\(fx.xcrun)")
        #expect(kinds(fx.axe) == ["read", "touch"], "\(fx.axe)")
        await fx.cleanup()
    }

    @Test func androidAGuardedSwipeResolvesTheDeviceBeforeItsReads() async throws {
        let fx = try Droid(screen)
        _ = try await fx.run("device.swipe", with(["x1": .number(540), "y1": .number(1800), "x2": .number(540), "y2": .number(900)]))
        #expect(kinds(fx.adb) == ["devices", "read", "read", "touch"], "\(fx.adb)")   // the classifying read, the sig read
        await fx.cleanup()
    }

    @Test func androidAPointWhoseScreenChangedBetweenTheReadAndTheTouchIsRefusedUntouched() async throws {
        let fx = try Droid(screen)
        try fx.showAfterNextRead(xml([ax("Pagar", "[0,0][300,100]", clickable: true), ax("Menu", "[0,500][300,600]", clickable: true)]))
        let e = await failure { try await fx.run("device.tap", with(["x": .number(150), "y": .number(550)])) }
        #expect(e?.code == .conflict && e?.message.contains("a tela mudou entre a leitura e o toque") == true, "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func iosAPointWhoseScreenChangedBetweenTheReadAndTheTouchIsRefusedUntouched() async throws {
        let fx = try Sim(iosScreen)
        try fx.showAfterNextRead(app([el("Button", "Pagar", (0, 40, 100, 40)), el("Button", "Menu", (0, 400, 100, 40))]))
        let e = await failure { try await fx.run("device.tap", with(["x": .number(50), "y": .number(420)])) }
        #expect(e?.code == .conflict && e?.message.contains("a tela mudou") == true, "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func aPointOnAnUnchangedScreenIsTouchedAndWithoutTheGuardNothingChanges() async throws {
        let fx = try Droid(screen)
        #expect(try await fx.run("device.tap", with(["x": .number(150), "y": .number(550)])) == .object([:]))
        #expect(fx.touches == ["-s R58M shell input tap 150 550"], "\(fx.touches)")
        // unguarded: one device check, no read, as before
        let before = fx.adb.count
        _ = try await fx.run("device.tap", ["x": .number(150), "y": .number(550)])
        #expect(kinds(Array(fx.adb.dropFirst(before))) == ["devices", "touch"], "\(fx.adb)")
        await fx.cleanup()
    }

    @Test func aGuardedPlanStepWithoutExpectSigSettlesBeforeTheNextStepReads() async throws {
        // a Device stand-in: a guarded tap/swipe reads, then touches; `settle: stable` is two equal reads after the touch
        actor Device {
            var calls: [String] = []
            func act(_ c: String, _ a: [String: JSONValue]) -> JSONValue {
                if a["guard"] != nil { calls.append("read") }
                calls.append(c)
                if a["settle"] == .string("stable") { calls += ["read", "read"] }
                return .object([:])
            }
        }
        let d = Device()
        var runner = FlowRunner(classify: { _ in false }) { c, a async throws(ProtocolError) in await d.act(c, a) }
        runner.guarded = true
        let plan = try FlowPlan.parse(Data(#"{"steps":[{"action":"tap","target":"Voltar"},{"action":"text","target":"","text":"oi"},{"action":"key","target":"Enter"},{"action":"tap","target":"150,550"}]}"#.utf8))
        #expect(try await runner.run(plan) == .object(["ok": .bool(true), "steps": .number(4)]))
        let calls = await d.calls
        // wg3: Enter is an activation key, guarded too (its read)
        #expect(calls == ["read", "device.tap", "read", "read", "device.text", "read", "read", "read", "device.key", "read", "read",
                          "read", "device.tap"], "\(calls)")   // the last step: nothing after it to settle for
        // without the guard (or confirmed) nothing changes: no settle
        let u = Device()
        _ = try await FlowRunner(classify: { _ in false }) { c, a async throws(ProtocolError) in await u.act(c, a) }.run(plan)
        let plain = await u.calls
        #expect(plain == ["device.tap", "device.text", "device.key", "device.tap"], "\(plain)")
    }

    @Test func theAndroidReFindAfterNodeGoneTakesTheLookAlikeAtTheSameBoundsNotTheFirst() async throws {
        let srv = try FakeHelper(installed: true); defer { srv.stop() }
        let fx = try Helped(srv)
        await fx.ready()
        let voltar = hn([1], "Voltar", id: "com.shop:id/back", [0, 0, 300, 100], clk: true)
        // the fresh read after `node gone`: an identical Voltar first, far away, then the classified one at its bounds
        let fresh = dumpOf([hn([0], "Voltar", id: "com.shop:id/back", [0, 1800, 300, 1900], clk: true),
                            hn([2], "Voltar", id: "com.shop:id/back", [1, 1, 301, 101], clk: true)])
        srv.set(nodes: dumpOf([voltar]), goneClicks: 1)
        srv.set(dumps: [dumpOf([voltar]), fresh])
        _ = try await fx.run("device.tap", with(["text": .string("Voltar")]))
        let c = srv.ops.filter { $0.contains(#""op":"click""#) }
        #expect(c.count == 2 && c[1].contains(#""path":[2]"#), "\(c)")
        // two look-alikes both within the tolerance: refused, nothing touched at an old centre
        srv.set(nodes: dumpOf([voltar]), goneClicks: 1)
        srv.set(dumps: [dumpOf([voltar]), dumpOf([hn([0], "Voltar", id: "com.shop:id/back", [0, 0, 300, 100], clk: true),
                                                  hn([2], "Voltar", id: "com.shop:id/back", [2, 2, 302, 102], clk: true)])])
        let before = srv.ops.count
        let e = await failure { try await fx.run("device.tap", with(["text": .string("Voltar")])) }
        #expect(e?.code == .conflict, "\(String(describing: e))")
        let after = srv.ops.dropFirst(before)
        #expect(after.filter { $0.contains(#""op":"click""#) }.count == 1 && !after.contains { $0.contains(#""op":"tap""#) }, "\(after)")
        #expect(!fx.adb.contains { $0.contains("input tap") }, "\(fx.adb)")
        await fx.cleanup()
    }
}

// wg3: an activation `device.key` (Enter, Return, NUMPAD_ENTER, DPAD_CENTER/23, SPACE/62) with the guard classifies what
// it presses in its own read: Android the focused node (none: refused); a focused text field or, on iOS, no readable focus:
// every clickable of the screen. Navigation keys are never classified. A swipe classifies its end point too; a plan's
// `launch pkg/Activity` its activity's name. Through the real `DeviceService` on the fakes above.

/// A checkout: the focused node (or none) among "Voltar" and "Excluir conta".
private func focusOn(_ label: String?) -> String {
    xml([ax("Voltar", "[0,0][300,100]", clickable: true, focused: label == "Voltar"),
         ax("Excluir conta", "[0,2000][1080,2200]", clickable: true, focused: label == "Excluir conta")])
}

struct FlowGuardKeyTests {
    private func keys(_ fx: Droid) -> [String] { fx.adb.filter { $0.contains("shell input keyevent") } }

    @Test func androidEnterWithFocusOnExcluirContaIsRefusedAndOnVoltarSent() async throws {
        let fx = try Droid(focusOn("Excluir conta"))
        let e = await failure { try await fx.run("device.key", with(["key": .string("ENTER")])) }
        #expect(destructive(e), "\(String(describing: e))")
        #expect(keys(fx).isEmpty, "\(fx.adb)")
        try fx.show(focusOn("Voltar"))
        #expect(try await fx.run("device.key", with(["key": .string("ENTER")])) == .object([:]))
        #expect(keys(fx) == ["-s R58M shell input keyevent 66"], "\(fx.adb)")
        await fx.cleanup()
    }

    @Test func dpadCenterSpaceNumpadEnterAndTheNumericKeycodeFollowTheSameRule() async throws {
        let fx = try Droid(focusOn("Excluir conta"))
        for k in ["DPAD_CENTER", "SPACE", "23", "62", "66", "NUMPAD_ENTER", "Return", "KEYCODE_ENTER"] {
            let e = await failure { try await fx.run("device.key", with(["key": .string(k)])) }
            #expect(destructive(e), "\(k): \(String(describing: e))")
        }
        #expect(keys(fx).isEmpty, "\(fx.adb)")
        try fx.show(focusOn("Voltar"))
        for k in ["DPAD_CENTER", "SPACE", "23"] { _ = try await fx.run("device.key", with(["key": .string(k)])) }
        #expect(keys(fx) == ["-s R58M shell input keyevent 23", "-s R58M shell input keyevent 62", "-s R58M shell input keyevent 23"], "\(fx.adb)")
        await fx.cleanup()
    }

    @Test func tabArrowsBackAndHomeAreNeverClassified() async throws {
        let fx = try Droid(focusOn("Excluir conta"))
        for k in ["TAB", "BACK", "ArrowDown", "HOME", "61"] { _ = try await fx.run("device.key", with(["key": .string(k)])) }
        #expect(keys(fx).count == 5, "\(fx.adb)")
        #expect(!fx.adb.contains { $0.contains("uiautomator") }, "\(fx.adb)")   // no read: nothing classified
        await fx.cleanup()
    }

    @Test func androidNoFocusedNodeInTheReadRefusesTheActivation() async throws {
        let fx = try Droid(focusOn(nil))
        let e = await failure { try await fx.run("device.key", with(["key": .string("ENTER")])) }
        #expect(destructive(e) && e?.message.contains("no focused node") == true, "\(String(describing: e))")
        #expect(keys(fx).isEmpty, "\(fx.adb)")
        await fx.cleanup()
    }

    @Test func androidEnterInAFocusedFieldOfACheckoutWithPagarIsRefused() async throws {
        let card = ax("Cartão", cls: "EditText", "[0,500][1080,600]", clickable: true, focused: true)
        let fx = try Droid(xml([card, ax("Pagar", "[0,2000][1080,2200]", clickable: true)]))
        let e = await failure { try await fx.run("device.key", with(["key": .string("Enter")])) }
        #expect(destructive(e), "\(String(describing: e))")
        try fx.show(xml([card, ax("Voltar", "[0,0][300,100]", clickable: true)]))
        #expect(try await fx.run("device.key", with(["key": .string("Enter")])) == .object([:]))
        #expect(keys(fx) == ["-s R58M shell input keyevent 66"], "\(fx.adb)")
        await fx.cleanup()
    }

    @Test func iosReturnWithoutReadableFocusIsRefusedOnAScreenWithADestructiveButtonAndSentOnABenignOne() async throws {
        let fx = try Sim(app([el("Button", "Voltar", (0, 40, 100, 40)), el("Button", "Excluir conta", (0, 700, 390, 60))]))
        let e = await failure { try await fx.run("device.key", with(["key": .string("Return")])) }
        #expect(destructive(e), "\(String(describing: e))")
        try fx.show(app([el("Button", "Voltar", (0, 40, 100, 40), focused: true), el("Button", "Excluir conta", (0, 700, 390, 60))]))
        #expect(try await fx.run("device.key", with(["key": .string("Return")])) == .object([:]))   // the focus is readable: Voltar
        try fx.show(app([el("Button", "Voltar", (0, 40, 100, 40))]))
        #expect(try await fx.run("device.key", with(["key": .string("Space")])) == .object([:]))
        #expect(fx.axe.filter { $0.hasPrefix("key ") }.count == 2, "\(fx.axe)")
        await fx.cleanup()
    }

    @Test func aSwipeFromABenignStartToLixeiraIsRefused() async throws {
        let fx = try Droid(xml([ax("Notas", "[0,0][1080,200]", clickable: true), ax("Lixeira", "[0,2000][1080,2200]", clickable: true)]))
        let e = await failure { try await fx.run("device.swipe", with(["x1": .number(540), "y1": .number(100), "x2": .number(540), "y2": .number(2100)])) }
        #expect(destructive(e), "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        _ = try await fx.run("device.swipe", with(["x1": .number(540), "y1": .number(100), "x2": .number(540), "y2": .number(1000)]))
        #expect(fx.touches.count == 1, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func aPlansLaunchOfTransferActivityIsRefusedAndHomeActivityRuns() async throws {
        actor Sent { var c: [String] = []; func add(_ s: String) { c.append(s) } }
        let sent = Sent()
        let r = FlowRunner { c, _ async throws(ProtocolError) in await sent.add(c); return .object([:]) }
        let bad = try FlowPlan.parse(Data(#"{"steps":[{"action":"launch","target":"com.app/.HomeActivity"},{"action":"launch","target":"com.app/.TransferActivity"}]}"#.utf8))
        #expect(try await r.run(bad) == .object(["ok": .bool(false), "refused": .string("destructive"), "at": .number(2), "done": .number(1)]))
        #expect(try await r.run(try FlowPlan.parse(Data(#"{"steps":[{"action":"launch","target":"com.app"}]}"#.utf8))) == .object(["ok": .bool(true), "steps": .number(1)]))
        #expect(await sent.c == ["device.launch", "device.launch"])
        #expect(FlowClassifier.labels(FlowPlan.Step(action: "launch", target: "com.app/com.app.pay.CheckoutActivity"), nodes: []) == ["com", "app", "pay", "checkout"])
    }

    @Test func theRunnerGuardsActivationKeysOnlyAndNothingOnceConfirmed() async throws {
        actor Sent { var args: [[String: JSONValue]] = []; func add(_ a: [String: JSONValue]) { args.append(a) } }
        let plan = try FlowPlan.parse(Data(#"{"steps":[{"action":"key","target":"TAB"},{"action":"key","target":"ENTER"},{"action":"key","target":"DPAD_CENTER"},{"action":"key","target":"Back"},{"action":"key","target":"62"}]}"#.utf8))
        for confirmed in [false, true] {
            let sent = Sent()
            var r = FlowRunner(confirmed: confirmed) { _, a async throws(ProtocolError) in await sent.add(a); return .object([:]) }
            r.guarded = true
            _ = try await r.run(plan)
            let g: JSONValue? = confirmed ? nil : .string("destructive")
            #expect(await sent.args.map { $0["guard"] } == [nil, g, g, nil, g])
        }
    }

    @Test func withoutTheGuardEnterIsSentAsBeforeWithNoRead() async throws {
        let fx = try Droid(focusOn("Excluir conta"))
        #expect(try await fx.run("device.key", ["key": .string("ENTER")]) == .object([:]))
        #expect(keys(fx) == ["-s R58M shell input keyevent 66"], "\(fx.adb)")
        #expect(!fx.adb.contains { $0.contains("uiautomator") }, "\(fx.adb)")
        let e = await failure { try await fx.run("device.key", ["key": .string("TAB"), "guard": .string("off")]) }
        #expect(e?.code == .invalidArgs, "\(String(describing: e))")
        await fx.cleanup()
    }
}

// wg4 (M-a of rev-g): the sig of wg2's second read has no positions (list rows without id and OCR items are out of it),
// so that read classifies what lies under the point again: a destructive label there refuses with `destructive:`.
// Through the real `DeviceService` on the fakes above.

/// A list without ids: `top` at 1150–1250, `bottom` at 1350–1450 (the rows are out of the sig).
private func rows(_ top: String, _ bottom: String) -> String {
    xml([ax("Caixa de entrada", cls: "TextView", "[0,0][1080,120]"),
         ax(id: "com.mail:id/list", cls: "RecyclerView", "[0,1100][1080,1500]", [ax(top, cls: "TextView", "[0,1150][1080,1250]", clickable: true),
                                                         ax(bottom, cls: "TextView", "[0,1350][1080,1450]", clickable: true)])])
}
private func iosRows(_ top: String, _ bottom: String) -> String {
    app([el("StaticText", "Caixa de entrada", (0, 40, 390, 40)),
         el("Table", "", (0, 300, 390, 300), [el("Cell", top, (0, 380, 390, 40)), el("Cell", bottom, (0, 460, 390, 40))])])
}

struct FlowGuardSecondReadTests {
    private func reads(_ log: [String]) -> Int { log.filter { $0.contains("uiautomator dump") || $0.hasPrefix("describe-ui") }.count }

    @Test func theSwappedRowsKeepTheSig() {
        let sig = { (x: String) in ScreenSignature.compute(ScreenModel.build(UITree.parse(Data(x.utf8)).nodes)) }
        #expect(sig(rows("Arquivar", "Fotos")) == sig(rows("Excluir", "Arquivar")))
    }

    @Test func androidExcluirUnderThePointOnlyInTheSecondReadIsRefusedUntouched() async throws {
        let fx = try Droid(rows("Arquivar", "Fotos"))
        try fx.showAfterNextRead(rows("Excluir", "Arquivar"))
        let e = await failure { try await fx.run("device.tap", with(["x": .number(540), "y": .number(1200)])) }
        #expect(destructive(e) && e?.message.contains("Excluir") == true, "\(String(describing: e))")
        #expect(fx.touches.isEmpty && reads(fx.adb) == 2, "\(fx.adb)")
        await fx.cleanup()
    }

    @Test func iosExcluirUnderThePointOnlyInTheSecondReadIsRefusedUntouched() async throws {
        let fx = try Sim(iosRows("Arquivar", "Fotos"))
        try fx.showAfterNextRead(iosRows("Excluir", "Arquivar"))
        let e = await failure { try await fx.run("device.tap", with(["x": .number(195), "y": .number(400)])) }
        #expect(destructive(e), "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func androidAnOCRBoxOverADestructiveRowInTheSecondReadIsRefused() async throws {
        // the OCR box (100,1150)–(500,1230), centre 300,1190: nothing under it in the first read, "Excluir" in the second
        let fx = try Droid(rows("", ""), ocr: FakeOCR([OCRItem(text: "Iniciar partida", confidence: 0.9, box: CGRect(x: 100, y: 1150, width: 400, height: 80))]))
        try fx.showAfterNextRead(rows("Excluir", ""))
        let e = await failure { try await fx.run("device.tap", with(["text": .string("Iniciar partida")])) }
        #expect(destructive(e) && e?.message.contains("Excluir") == true, "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func iosAnOCRBoxOverADestructiveRowInTheSecondReadIsRefused() async throws {
        // 1170×2532 px over 390×844 pt: the box (300,1140)–(900,1260) px is (100,380)–(300,420) pt, the top row
        let fx = try Sim(iosRows("", ""), ocr: FakeOCR([OCRItem(text: "Iniciar partida", confidence: 0.9, box: CGRect(x: 300, y: 1140, width: 600, height: 120))]))
        _ = try await fx.run("device.ui")   // the point size the OCR scales by
        try fx.show(iosRows("", ""))
        try fx.showAfterNextRead(iosRows("Excluir", ""))
        let e = await failure { try await fx.run("device.tap", with(["text": .string("Iniciar partida")])) }
        #expect(destructive(e), "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func anOCRBoxWithNoLabelIsStillRefused() {
        var blank = UINode(ref: "o1", cls: "ocr", text: "", desc: "", id: "", bounds: CGRect(x: 300, y: 2000, width: 400, height: 100),
                           clickable: true, depth: 0)
        blank.ocr = true
        #expect(throws: ProtocolError.self) {
            try FlowClassifier.guardCheck(FlowPlan.Step(action: "tap", target: "Iniciar"), nodes: UITree.parse(Data(rows("", "").utf8)).nodes, touching: blank)
        }
    }

    @Test func androidASwipeEndingOnLixeiraOnlyInTheSecondReadIsRefused() async throws {
        let fx = try Droid(rows("Fotos", "Arquivar"))
        try fx.showAfterNextRead(rows("Lixeira", "Arquivar"))
        let e = await failure { try await fx.run("device.swipe", with(["x1": .number(540), "y1": .number(1400), "x2": .number(540), "y2": .number(1200)])) }
        #expect(destructive(e) && e?.message.contains("Lixeira") == true, "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func iosASwipeEndingOnLixeiraOnlyInTheSecondReadIsRefused() async throws {
        let fx = try Sim(iosRows("Fotos", "Arquivar"))
        try fx.showAfterNextRead(iosRows("Lixeira", "Arquivar"))
        let e = await failure { try await fx.run("device.swipe", with(["x1": .number(195), "y1": .number(480), "x2": .number(195), "y2": .number(400)])) }
        #expect(destructive(e), "\(String(describing: e))")
        #expect(fx.touches.isEmpty, "\(fx.touches)")
        await fx.cleanup()
    }

    @Test func androidAnEqualBenignSecondReadTouchesOnce() async throws {
        let fx = try Droid(rows("Arquivar", "Fotos"))
        _ = try await fx.run("device.tap", with(["x": .number(540), "y": .number(1200)]))
        #expect(fx.touches == ["-s R58M shell input tap 540 1200"] && reads(fx.adb) == 2, "\(fx.adb)")
        await fx.cleanup()
    }

    @Test func iosAnEqualBenignSecondReadTouchesOnce() async throws {
        let fx = try Sim(iosRows("Arquivar", "Fotos"))
        _ = try await fx.run("device.tap", with(["x": .number(195), "y": .number(400)]))
        #expect(fx.touches.count == 1 && reads(fx.axe) == 2, "\(fx.axe)")
        await fx.cleanup()
    }

    @Test func withoutTheGuardNothingChanges() async throws {
        let fx = try Droid(rows("Arquivar", "Fotos"))
        try fx.showAfterNextRead(rows("Excluir", "Arquivar"))
        _ = try await fx.run("device.tap", ["text": .string("Arquivar")])   // one read, as before
        #expect(reads(fx.adb) == 1 && fx.touches.count == 1, "\(fx.adb)")
        _ = try await fx.run("device.tap", ["x": .number(540), "y": .number(1200)])   // a point: no read at all
        #expect(reads(fx.adb) == 1 && fx.touches.count == 2, "\(fx.adb)")
        await fx.cleanup()
    }
}

// wg5 (m1, m2, m3 of rev-g): gamepad and unknown keycodes as activation, a typed line break as Enter, and a guarded
// helper click that fails (or is never answered) never followed by a touch at the centre. Through the real
// `DeviceService` on the fakes above.

/// A checkout: the focused node (or none) among "Voltar" and "Pagar".
private func payFocus(_ label: String?) -> String {
    xml([ax("Voltar", "[0,0][300,100]", clickable: true, focused: label == "Voltar"),
         ax("Pagar", "[0,2000][1080,2200]", clickable: true, focused: label == "Pagar")])
}

struct FlowGuardActivationTests {
    private func keys(_ fx: Droid) -> [String] { fx.adb.filter { $0.contains("shell input keyevent") } }

    @Test func gamepadButtonAAndStartWithFocusOnExcluirContaAreRefusedAndOnVoltarSent() async throws {
        let fx = try Droid(focusOn("Excluir conta"))
        for k in ["96", "108"] {
            let e = await failure { try await fx.run("device.key", with(["key": .string(k)])) }
            #expect(destructive(e), "\(k): \(String(describing: e))")
        }
        #expect(keys(fx).isEmpty, "\(fx.adb)")
        try fx.show(focusOn("Voltar"))
        for k in ["96", "108"] { _ = try await fx.run("device.key", with(["key": .string(k)])) }
        #expect(keys(fx) == ["-s R58M shell input keyevent 96", "-s R58M shell input keyevent 108"], "\(fx.adb)")
        await fx.cleanup()
    }

    @Test func theActivationListHoldsTheGamepadConfirmButtonsAndNotSelectOrB() {
        for c: Int32 in [96, 108, 23, 66] { #expect(FlowClassifier.activationKeycodes.contains(c), "\(c)") }
        for c: Int32 in [97, 109] { #expect(!FlowClassifier.activationKeycodes.contains(c), "\(c)") }
        #expect(FlowClassifier.activation("96", ios: false) && FlowClassifier.activation("108", ios: false))
        #expect(FlowClassifier.activation("96", ios: nil))   // the runner, which does not know the platform
    }

    @Test func anUnknownNumericKeycodeIsAnActivationAndNamedNavigationKeysAreNot() async throws {
        #expect(FlowClassifier.activation("250", ios: false) && FlowClassifier.activation("109", ios: false))
        for k in ["4", "3", "61", "19", "BACK", "TAB", "HOME", "DPAD_UP"] { #expect(!FlowClassifier.activation(k, ios: false), "\(k)") }
        let fx = try Droid(focusOn("Excluir conta"))
        let e = await failure { try await fx.run("device.key", with(["key": .string("250")])) }
        #expect(destructive(e), "\(String(describing: e))")
        _ = try await fx.run("device.key", with(["key": .string("4")]))
        #expect(keys(fx) == ["-s R58M shell input keyevent 4"], "\(fx.adb)")
        await fx.cleanup()
    }

    @Test func androidTextWithALineBreakWithFocusOnPagarIsRefusedAndWithoutOneTyped() async throws {
        let fx = try Droid(payFocus("Pagar"))
        for t in ["olá\n", "ola\r", "ola\r\n"] {
            let e = await failure { try await fx.run("device.text", with(["text": .string(t)])) }
            #expect(destructive(e), "\(t.debugDescription): \(String(describing: e))")
        }
        #expect(!fx.adb.contains { $0.contains("shell input") }, "\(fx.adb)")
        // no line break: not classified, no read (device.text is ASCII-only on Android, so "ola")
        let reads = fx.adb.filter { $0.contains("uiautomator") }.count
        #expect(try await fx.run("device.text", with(["text": .string("ola")])) == .object([:]))
        #expect(fx.adb.filter { $0.contains("shell input text") } == ["-s R58M shell input text 'ola'"], "\(fx.adb)")
        #expect(fx.adb.filter { $0.contains("uiautomator") }.count == reads, "\(fx.adb)")
        await fx.cleanup()
    }

    @Test func androidTextWithALineBreakWithFocusOnVoltarPassesTheGuard() async throws {
        let fx = try Droid(payFocus("Voltar"))
        let e = await failure { try await fx.run("device.text", with(["text": .string("ola\n")])) }
        #expect(!destructive(e), "\(String(describing: e))")   // classified and passed (Android then refuses a non-ASCII \n itself)
        #expect(fx.adb.contains { $0.contains("uiautomator") }, "\(fx.adb)")
        await fx.cleanup()
    }

    @Test func iosTextWithALineBreakOnAScreenWithADestructiveClickableIsRefusedAndOlaTyped() async throws {
        let fx = try Sim(app([el("Button", "Voltar", (0, 40, 100, 40)), el("Button", "Pagar", (0, 700, 390, 60))]))
        let e = await failure { try await fx.run("device.text", with(["text": .string("olá\n")])) }
        #expect(destructive(e), "\(String(describing: e))")
        #expect(!fx.axe.contains { $0.hasPrefix("type ") }, "\(fx.axe)")
        #expect(try await fx.run("device.text", with(["text": .string("ola")])) == .object([:]))   // US keyboard only on iOS
        #expect(fx.axe.filter { $0.hasPrefix("type ") }.count == 1, "\(fx.axe)")
        await fx.cleanup()
    }

    @Test func theRunnerGuardsATextWithALineBreakOnly() async throws {
        actor Sent { var args: [[String: JSONValue]] = []; func add(_ a: [String: JSONValue]) { args.append(a) } }
        let plan = try FlowPlan.parse(Data(#"{"steps":[{"action":"text","target":"","text":"olá"},{"action":"text","target":"","text":"olá\n"},{"action":"key","target":"96"}]}"#.utf8))
        let sent = Sent()
        var r = FlowRunner { _, a async throws(ProtocolError) in await sent.add(a); return .object([:]) }
        r.guarded = true
        _ = try await r.run(plan)
        #expect(await sent.args.map { $0["guard"] } == [nil, .string("destructive"), .string("destructive")])
    }

    private func helped(_ dump: String) async throws -> (FakeHelper, Helped) {
        let srv = try FakeHelper(installed: true)
        let fx = try Helped(srv)
        await fx.ready()
        srv.set(nodes: dump)
        return (srv, fx)
    }
    private func centreTouched(_ srv: FakeHelper, _ fx: Helped) -> Bool {
        srv.ops.contains { $0.contains(#""op":"tap""#) } || fx.adb.contains { $0.contains("input tap") }
    }
    private let voltar = dumpOf([hn([0], "Voltar", id: "com.shop:id/back", [0, 0, 300, 100], clk: true)])

    @Test func anyOtherHelperErrorIsRefusedWithTheGuardAndTapsTheCentreWithout() async throws {
        let (srv, fx) = try await helped(voltar); defer { srv.stop() }
        srv.set(clickError: "boom")
        let e = await failure { try await fx.run("device.tap", with(["text": .string("Voltar")])) }
        #expect(e?.code == .conflict && e?.message.contains("boom") == true && !destructive(e), "\(String(describing: e))")
        #expect(!centreTouched(srv, fx), "\(srv.ops) \(fx.adb)")
        _ = try await fx.run("device.tap", ["text": .string("Voltar")])   // without the guard: the centre, as today
        #expect(srv.ops.contains { $0.contains(#""op":"tap""#) && $0.contains(#""x":150"#) && $0.contains(#""y":50"#) }, "\(srv.ops)")
        await fx.cleanup()
    }

    @Test func aGuardedClickTheHelperNeverAnswersIsRefusedNotTouchedAgain() async throws {
        let (srv, fx) = try await helped(voltar); defer { srv.stop() }
        srv.set(dropClicks: true)
        let e = await failure { try await fx.run("device.tap", with(["text": .string("Voltar")])) }
        #expect(e?.code == .conflict && !destructive(e), "\(String(describing: e))")
        #expect(srv.ops.filter { $0.contains(#""op":"click""#) }.count == 1, "\(srv.ops)")
        #expect(!centreTouched(srv, fx), "\(srv.ops) \(fx.adb)")
        await fx.cleanup()
    }
}
