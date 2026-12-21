// Profile engine: each profile is an APFS clone of a real Electron app with its own bundle id,
// icon and --user-data-dir, so it gets its own Dock icon, windows and sign-in.
import AppKit
import CryptoKit

let fm = FileManager.default
let home = fm.homeDirectoryForCurrentUser
let profilesDir = home.appendingPathComponent("Applications/AI Profiles")
let supportDir = home.appendingPathComponent("Library/Application Support")
let iconsDir = supportDir.appendingPathComponent("AIGENT/Icons")
let launcherBinary = "/Applications/AIGENT.app/Contents/MacOS/AIGENT"
let signingCert = "AI Launcher Local"
// ponytail: hardcoded list; add an entry for any other Electron app (Gemini, Perplexity...).
let knownApps = ["Claude", "ChatGPT"]
let palette = ["#0A84FF", "#30D158", "#BF5AF2", "#FF375F", "#40C8E0", "#5E5CE6", "#FF9F0A", "#FF453A"]

/// How a profile's icon looks. Stored in the profile's Info.plist so rebuilds keep it.
struct Look: Equatable {
    var badge: String        // 0–2 characters; empty = no badge
    var color: String        // badge color, "#RRGGBB"
    var imagePath: String?   // custom base image instead of the app's icon
    var glyph = false        // true: the whole icon is `badge` (an emoji or letter) on a `color` tile
    var framed = false       // true: shrink the icon into a grey frame (the look macOS gives legacy icons)

    static func defaults(for name: String) -> Look {
        let idx = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xffff } % palette.count
        return Look(badge: String(name.first(where: { $0.isLetter || $0.isNumber }) ?? "?").uppercased(), color: palette[idx])
    }

    /// Info.plist (or queued-change) keys. AILImage is always written ("" = none) so merges can clear it.
    var plist: [String: Any] { ["AILBadge": badge, "AILColor": color, "AILImage": imagePath ?? "", "AILGlyph": glyph, "AILFramed": framed] }
    static func from(_ i: [String: Any], name: String) -> Look {
        let d = defaults(for: name), img = i["AILImage"] as? String ?? ""
        return Look(badge: i["AILBadge"] as? String ?? d.badge, color: i["AILColor"] as? String ?? d.color, imagePath: img.isEmpty ? nil : img,
                    glyph: i["AILGlyph"] as? Bool ?? false, framed: i["AILFramed"] as? Bool ?? false)
    }
}

struct Profile: Identifiable, Hashable {
    let url: URL
    var id: String { url.path }
    var info: [String: Any] { NSDictionary(contentsOf: url.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:] }
    var name: String { info["AILName"] as? String ?? url.deletingPathExtension().lastPathComponent }
    var source: URL { URL(fileURLWithPath: info["AILSource"] as? String ?? "") }
    var dataDir: URL { URL(fileURLWithPath: info["AILDataDir"] as? String ?? "") }
    var isCurrent: Bool { (info["AILSourceVersion"] as? String) == version(of: source) }
    var look: Look { .from(info, name: name) }
    /// Changes saved while the profile was running; applied on its next launch (or Restart).
    var pendingURL: URL { dataDir.appendingPathComponent(".aigent-pending.plist") }
    var pending: [String: Any]? { NSDictionary(contentsOf: pendingURL) as? [String: Any] }
}

func version(of app: URL) -> String? {
    (NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")))?["CFBundleVersion"] as? String
}

@discardableResult
func run(_ tool: String, _ args: [String]) throws -> Data {
    let p = Process(), out = Pipe(), err = Pipe()
    p.executableURL = URL(fileURLWithPath: tool); p.arguments = args
    p.standardOutput = out; p.standardError = err
    try p.run()
    let data = out.fileHandleForReading.readDataToEndOfFile()
    let errData = err.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw failure("\((tool as NSString).lastPathComponent) failed: \(String(decoding: errData, as: UTF8.self))") }
    return data
}

func failure(_ message: String) -> NSError { NSError(domain: "AIGENT", code: 1, userInfo: [NSLocalizedDescriptionKey: message]) }
func slug(_ s: String) -> String { s.lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined() }
func shQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

extension NSColor {
    convenience init?(hex: String) {
        guard let v = UInt32(hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")), radix: 16) else { return nil }
        self.init(srgbRed: CGFloat(v >> 16 & 0xff) / 255, green: CGFloat(v >> 8 & 0xff) / 255, blue: CGFloat(v & 0xff) / 255, alpha: 1)
    }
    var hex: String {
        let c = usingColorSpace(.sRGB) ?? self
        return String(format: "#%02X%02X%02X", Int(round(c.redComponent * 255)), Int(round(c.greenComponent * 255)), Int(round(c.blueComponent * 255)))
    }
}

// MARK: Icons

/// The profile icon: app icon (or custom image) with an optional colored badge, or a big emoji/letter tile.
/// Everything stays inside the standard icon shape (824 pt tile in a 1024 canvas); anything sticking out
/// makes macOS treat it as a legacy icon and shrink it into a grey frame.
func renderIcon(source: URL, look: Look) -> NSImage {
    // The app's own .icns, not NSWorkspace's icon: that one is pre-styled (Tinted/Clear) and macOS styles it again.
    let icns = (Bundle(url: source)?.object(forInfoDictionaryKey: "CFBundleIconFile") as? String).map {
        source.appendingPathComponent("Contents/Resources/\($0.hasSuffix(".icns") ? $0 : $0 + ".icns")") }
    let base = look.imagePath.flatMap { NSImage(contentsOfFile: $0) } ?? icns.flatMap { NSImage(contentsOf: $0) }
        ?? NSWorkspace.shared.icon(forFile: source.path)
    return NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { rect in
        if look.framed {
            // Drawn ourselves (not left to macOS) so it looks the same on every macOS version.
            var inner = look; inner.framed = false
            NSGradient(starting: NSColor(white: 0.30, alpha: 1), ending: NSColor(white: 0.16, alpha: 1))!
                .draw(in: NSBezierPath(roundedRect: rect.insetBy(dx: 100, dy: 100), xRadius: 185, yRadius: 185), angle: -90)
            renderIcon(source: source, look: inner).draw(in: rect.insetBy(dx: 176, dy: 176))
            return true
        }
        if look.glyph {
            let tile = rect.insetBy(dx: 100, dy: 100)
            (NSColor(hex: look.color) ?? .systemBlue).setFill()
            NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185).fill()
            let text = look.badge.isEmpty ? "?" : look.badge
            let size: CGFloat = text.count > 1 ? 340 : 500
            let str = NSAttributedString(string: text, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: NSColor.white])
            let s = str.size()
            str.draw(at: NSPoint(x: tile.midX - s.width / 2, y: tile.midY - s.height / 2))
            return true
        }
        if look.imagePath != nil {
            // Custom images: aspect-fill a standard macOS icon squircle.
            let tile = rect.insetBy(dx: 100, dy: 100)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185).addClip()
            let s = max(tile.width / base.size.width, tile.height / base.size.height)
            let w = base.size.width * s, h = base.size.height * s
            base.draw(in: NSRect(x: tile.midX - w / 2, y: tile.midY - h / 2, width: w, height: h))
            NSGraphicsContext.restoreGraphicsState()
        } else {
            base.draw(in: rect)
        }
        guard !look.badge.isEmpty else { return true }
        let badge = NSRect(x: 565, y: 139, width: 320, height: 320)  // inside the tile's bottom-right corner
        (NSColor(hex: look.color) ?? .systemBlue).setFill(); NSBezierPath(ovalIn: badge).fill()
        NSColor.white.setStroke(); let ring = NSBezierPath(ovalIn: badge.insetBy(dx: 8, dy: 8)); ring.lineWidth = 16; ring.stroke()
        let size: CGFloat = look.badge.count > 1 ? 140 : 195
        let str = NSAttributedString(string: look.badge, attributes: [.font: NSFont.systemFont(ofSize: size, weight: .bold), .foregroundColor: NSColor.white])
        let s = str.size()
        str.draw(at: NSPoint(x: badge.midX - s.width / 2, y: badge.midY - s.height / 2))
        return true
    }
}

/// AIGENT's own icon: a violet squircle holding a 2×2 grid of app tiles, one lit up.
func renderAppIcon() -> NSImage {
    NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { rect in
        let tile = rect.insetBy(dx: 100, dy: 100)
        let shape = NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185)
        NSGradient(starting: NSColor(hex: "#5B4BF5")!, ending: NSColor(hex: "#B347E8")!)!.draw(in: shape, angle: -60)
        let gap: CGFloat = 44, cell = (tile.width - 2 * 120 - gap) / 2
        for (i, (cx, cy)) in [(0, 1), (1, 1), (0, 0), (1, 0)].enumerated() {
            let r = NSRect(x: tile.minX + 120 + CGFloat(cx) * (cell + gap), y: tile.minY + 120 + CGFloat(cy) * (cell + gap), width: cell, height: cell)
            (i == 1 ? NSColor(hex: "#FF9F6B")! : NSColor.white.withAlphaComponent(0.92)).setFill()
            NSBezierPath(roundedRect: r, xRadius: 56, yRadius: 56).fill()
        }
        return true
    }
}

/// .icns = "icns" + total length, then one "ic10" (1024px PNG) entry + its length (big-endian).
func writeIcns(_ image: NSImage, to url: URL) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8, samplesPerPixel: 4,
                               hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    image.draw(in: NSRect(x: 0, y: 0, width: 1024, height: 1024))
    NSGraphicsContext.restoreGraphicsState()
    let png = rep.representation(using: .png, properties: [:])!
    func be32(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).bigEndian) { Data($0) } }
    try (Data("icns".utf8) + be32(16 + png.count) + Data("ic10".utf8) + be32(8 + png.count) + png).write(to: url)
}

/// Copy a user-picked image into the launcher's own folder so the profile doesn't depend on the original file.
func importImage(_ url: URL) throws -> String {
    guard let img = NSImage(contentsOf: url), let tiff = img.tiffRepresentation,
          let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { throw failure("That file isn't an image.") }
    try fm.createDirectory(at: iconsDir, withIntermediateDirectories: true)
    let dest = iconsDir.appendingPathComponent("\(UUID().uuidString).png")
    try png.write(to: dest)
    return dest.path
}

// MARK: Build

func isRunning(_ url: URL) -> NSRunningApplication? {
    // runningApplications refreshes on the main run loop, so off-main it can still list an app that just
    // quit; confirm the process is really alive.
    NSWorkspace.shared.runningApplications.first { $0.bundleURL?.path == url.path && kill($0.processIdentifier, 0) == 0 }
}

/// Quit, apply any queued changes (rebuild), and reopen. Call off the main thread.
func restart(_ url: URL) throws {
    try quitAndWait(url)
    let p = url.path.hasPrefix(profilesDir.path) ? Profile(url: url) : nil
    open(try p.flatMap { $0.pending == nil ? nil : try update($0) } ?? url)
}

/// Normal quit (⌘Q), then wait up to 30 s for the process to exit. Call off the main thread.
func quitAndWait(_ url: URL) throws {
    guard let app = isRunning(url) else { return }
    let pid = app.processIdentifier
    app.terminate()
    for _ in 0..<300 where kill(pid, 0) == 0 { usleep(100_000) }
    if kill(pid, 0) == 0 { throw failure("“\(app.localizedName ?? url.lastPathComponent)” didn't quit (it may be asking to save something).") }
}

/// Give a Mach-O (thin or universal) new LC_UUIDs derived from `seed`. macOS's Local Network check also looks
/// the app up by executable UUID; a clone sharing the original's UUID gets mixed up with the original app
/// and is silently denied. Derived from the bundle ID, so it stays the same across rebuilds.
func patchUUID(_ file: URL, seed: String) throws {
    var d = try Data(contentsOf: file)
    func u32(_ o: Int, big: Bool) -> Int { let v = d[o..<o + 4].withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }; return Int(big ? v.bigEndian : v) }
    let magic = u32(0, big: true)
    let slices: [Int] = magic == 0xcafebabe || magic == 0xcafebabf
        // fat_arch is 20 bytes (32-bit offset at +8); fat_arch_64 is 32 bytes (64-bit offset at +8, low half at +12).
        ? (0..<u32(4, big: true)).map { magic == 0xcafebabe ? u32(8 + $0 * 20 + 8, big: true) : u32(8 + $0 * 32 + 12, big: true) }
        : [0]
    var patched = 0
    for base in slices where u32(base, big: false) == 0xfeedfacf { // 64-bit Mach-O
        var cmd = base + 32
        for _ in 0..<u32(base + 16, big: false) {
            if u32(cmd, big: false) == 0x1b { // LC_UUID
                let uuid = Insecure.MD5.hash(data: Data("\(seed)/\(u32(base + 4, big: false))".utf8))
                d.replaceSubrange(cmd + 8..<cmd + 24, with: Data(uuid)); patched += 1
            }
            cmd += u32(cmd + 4, big: false)
        }
    }
    guard patched > 0 else { throw failure("No LC_UUID found in \(file.lastPathComponent).") }
    try d.write(to: file)
}

/// Clone `source` into a profile bundle named `name`. Safe to re-run (used for updates and edits).
@discardableResult
func buildProfile(source: URL, name: String, dataDir existingDataDir: URL? = nil, look: Look? = nil) throws -> URL {
    let srcName = source.deletingPathExtension().lastPathComponent
    let display = "\(srcName) – \(name)"
    let dest = profilesDir.appendingPathComponent("\(display).app")
    let tmp = profilesDir.appendingPathComponent(".\(slug(display)).building.app")
    // Replacing a running app's bundle breaks it (Electron starts helpers from it later).
    if let app = isRunning(dest) { throw failure("Quit “\(app.localizedName ?? display)” first, then try again.") }
    // Same naming Multi-Claude used, so existing sign-ins carry over.
    let dataDir = existingDataDir ?? supportDir.appendingPathComponent("\(srcName)-\(name)")
    let look = look ?? .defaults(for: name)
    try fm.createDirectory(at: profilesDir, withIntermediateDirectories: true)
    try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
    try? fm.removeItem(at: tmp)
    try run("/bin/cp", ["-cR", source.path, tmp.path]) // APFS clone: ~0 extra disk

    let plistURL = tmp.appendingPathComponent("Contents/Info.plist")
    let plist = NSMutableDictionary(contentsOf: plistURL)!
    let realExec = plist["CFBundleExecutable"] as! String
    // Prefix kept from the old name: changing it would reset each profile's Keychain/privacy approvals.
    let bundleID = "local.ailauncher.\(slug(srcName)).\(slug(name))"
    plist["CFBundleIdentifier"] = bundleID
    plist["CFBundleDisplayName"] = display   // CFBundleName stays: Electron finds its helpers by it
    plist["CFBundleExecutable"] = "ail-launch"
    plist["CFBundleIconFile"] = "profile"
    // Leave links, file types and updates to the real app so clones don't steal them.
    for k in ["CFBundleIconName", "CFBundleURLTypes", "CFBundleDocumentTypes", "UTExportedTypeDeclarations", "SUFeedURL"] {
        plist.removeObject(forKey: k)
    }
    plist["SUEnableAutomaticChecks"] = false
    plist["AILName"] = name
    plist["AILSource"] = source.path
    plist["AILSourceVersion"] = version(of: source) ?? ""
    plist["AILDataDir"] = dataDir.path
    plist.addEntries(from: look.plist)
    plist.write(to: plistURL, atomically: true)

    try writeIcns(renderIcon(source: source, look: look), to: tmp.appendingPathComponent("Contents/Resources/profile.icns"))

    // Wrapper: rebuild if the real app updated or changes are queued, otherwise start the real app with this profile's data folder.
    // claude-config: optional isolated Claude Code config dir (e.g. one migrated from another tool).
    let macOS = tmp.appendingPathComponent("Contents/MacOS")
    // Local Network rules made by a prompt are bound to the binary's path *and* signing identifier. Profiles built
    // before the identifier became the bundle ID left rules (signing ID "Claude") that macOS still matches by path,
    // then silently denies the mismatch without prompting. A path of our own leaves those rules behind for good.
    let exec = "\(realExec) (AIGENT)"
    try fm.moveItem(at: macOS.appendingPathComponent(realExec), to: macOS.appendingPathComponent(exec))
    let script = """
    #!/bin/bash
    here="$(cd "$(dirname "$0")/../.." && pwd)"
    data=\(shQuote(dataDir.path))
    v=$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" \(shQuote(source.path))/Contents/Info.plist 2>/dev/null)
    stale=; [ -n "$v" ] && [ "$v" != \(shQuote(version(of: source) ?? "")) ] && stale=1
    [ -f "$data/.aigent-pending.plist" ] && stale=1
    if [ -n "$stale" ] && [ -x \(shQuote(launcherBinary)) ]; then
      \(shQuote(launcherBinary)) --rebuild "$here" --open >/dev/null 2>&1 &
      exit 0
    fi
    [ -d "$data/claude-config" ] && export CLAUDE_CONFIG_DIR="$data/claude-config"
    # Start the app as its own process (not exec) so macOS tracks its pid; exec breaks NSRunningApplication.
    "$(dirname "$0")/\(exec)" --user-data-dir="$data" "$@" </dev/null >/dev/null 2>&1 &
    disown
    """
    let wrapper = macOS.appendingPathComponent("ail-launch")
    try script.write(to: wrapper, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: wrapper.path)

    // ChatGPT (Codex) profiles: re-enable the Local Work executor, which the vendor code otherwise gates to
    // its own signed build. No-op on Claude profiles or if an update moves the gate. Must precede signing,
    // which reseals the framework and Info.plist this edits.
    patchCodexExecutor(tmp)

    // Team-bound entitlements (keychain groups, app groups, push...) only work under the vendor's
    // signature, so keep just the plain com.apple.security.* ones.
    let entData = try run("/usr/bin/codesign", ["-d", "--entitlements", ":-", source.path])
    var ents = (try? PropertyListSerialization.propertyList(from: entData, format: nil) as? [String: Any]) ?? [:]
    ents = ents.filter { $0.key.hasPrefix("com.apple.security.") && $0.key != "com.apple.security.application-groups" }
    let entFile = fm.temporaryDirectory.appendingPathComponent("ail-\(UUID().uuidString).plist")
    try PropertyListSerialization.data(fromPropertyList: ents, format: .xml, options: 0).write(to: entFile)
    defer { try? fm.removeItem(at: entFile) }
    // A stable local certificate keeps Keychain/privacy approvals across rebuilds; ad hoc changes every build.
    let signer = (try? run("/usr/bin/security", ["find-certificate", "-c", signingCert])) != nil ? signingCert : "-"
    try run("/usr/bin/codesign", ["--force", "--deep", "--sign", signer, "--preserve-metadata=entitlements", tmp.path])
    try patchUUID(macOS.appendingPathComponent(exec), seed: bundleID)
    // The real binary must carry the profile's bundle ID: macOS privacy checks (Local Network, Accessibility…)
    // match the running binary's identifier to an app, and silently deny when it doesn't match one.
    try run("/usr/bin/codesign", ["--force", "--sign", signer, "--identifier", bundleID, "--entitlements", entFile.path, macOS.appendingPathComponent(exec).path])
    try run("/usr/bin/codesign", ["--force", "--sign", signer, "--entitlements", entFile.path, tmp.path])

    if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
    try fm.moveItem(at: tmp, to: dest)
    _ = try? run("/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister", ["-f", dest.path])
    return dest
}

private func sha256hex(_ d: Data) -> String {
    SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined()
}

/// A re-signed ChatGPT (Codex) profile can't start the Local Work executor: the bundled code gates it to the
/// vendor's own signed build and otherwise throws "A required entitlement is not present." Flip that one gate
/// in app.asar so the profile uses the file-based installation id instead, then repair the two integrity layers
/// Electron checks so the edited bundle still launches — the asar header hash in Info.plist, and the digest of
/// that integrity dictionary embedded in the framework binary. Signing happens after this and reseals both.
///
/// Every step is guarded: on anything that isn't a current Codex build (a Claude profile with no app.asar here,
/// or a future build whose gate bytes no longer match) it returns having changed nothing, leaving a working
/// app without the executor rather than a broken one.
func patchCodexExecutor(_ app: URL) {
    let contents = app.appendingPathComponent("Contents")
    let asarURL = contents.appendingPathComponent("Resources/app.asar")
    guard var asar = try? Data(contentsOf: asarURL), asar.count > 16 else { return }

    func u32(_ o: Int) -> Int { (0..<4).reduce(0) { $0 | Int(asar[o+$1]) << (8*$1) } }
    // asar is a Chromium pickle: [12..16) = JSON header length, file data starts at 8 + the payload size.
    let jsonLen = u32(12)
    guard 16 + jsonLen <= asar.count else { return }
    let base = 8 + u32(4)

    // The gate reads `if(null==this.keychain || (null==e && "prod"===...)) return <file-based id>`. Forcing the
    // first test true takes that return, skipping the keychain path. Replacing only the fixed-length prefix of a
    // longer, unique context keeps every byte offset (JS ignores the padding spaces).
    let ctx = Data("null==this.keychain||null==e&&\"prod\"".utf8)
    let lead = "null==this.keychain"
    let repl = Data(("!0" + String(repeating: " ", count: lead.count - 2)).utf8)
    guard let hit = asar.range(of: ctx) else { return }
    if asar.range(of: ctx, in: hit.upperBound..<asar.endIndex) != nil { return }  // not unique → don't guess
    asar.replaceSubrange(hit.lowerBound..<(hit.lowerBound + lead.count), with: repl)

    // The header records a sha256 of each file plus per-block sha256s, and Electron verifies them when it reads
    // the file. Recompute them for the one file we changed, in the header JSON string (64-char hex → same length).
    let headerData = asar.subdata(in: 16..<(16 + jsonLen))
    guard var header = String(data: headerData, encoding: .utf8),
          let json = try? JSONSerialization.jsonObject(with: headerData) as? [String: Any] else { return }

    func findFile(_ node: [String: Any]) -> [String: Any]? {
        guard let files = node["files"] as? [String: Any] else { return nil }
        for v in files.values {
            guard let e = v as? [String: Any] else { continue }
            if e["files"] != nil { if let r = findFile(e) { return r } }
            else if let off = (e["offset"] as? String).flatMap(Int.init), let size = e["size"] as? Int,
                    (base + off) <= hit.lowerBound, hit.lowerBound < base + off + size { return e }
        }
        return nil
    }
    guard let entry = findFile(json),
          let off = (entry["offset"] as? String).flatMap(Int.init), let size = entry["size"] as? Int,
          let integ = entry["integrity"] as? [String: Any],
          let oldHash = integ["hash"] as? String, let blockSize = integ["blockSize"] as? Int,
          let oldBlocks = integ["blocks"] as? [String], blockSize > 0 else { return }

    let fileData = asar.subdata(in: (base + off)..<(base + off + size))
    var newBlocks: [String] = []
    var k = 0
    while k < fileData.count { let end = min(k + blockSize, fileData.count); newBlocks.append(sha256hex(fileData.subdata(in: k..<end))); k = end }

    // Replace only where there's exactly one match; bail otherwise so we never rewrite a look-alike hash.
    func replaceUnique(_ s: inout String, _ a: String, _ b: String) -> Bool {
        if a == b { return true }
        let parts = s.components(separatedBy: a)
        guard parts.count == 2 else { return false }
        s = parts.joined(separator: b); return true
    }
    guard oldBlocks.count == newBlocks.count else { return }
    guard replaceUnique(&header, oldHash, sha256hex(fileData)) else { return }
    for (o, n) in zip(oldBlocks, newBlocks) where !replaceUnique(&header, o, n) { return }

    guard let newHeader = header.data(using: .utf8), newHeader.count == jsonLen else { return }
    asar.replaceSubrange(16..<(16 + jsonLen), with: newHeader)
    guard (try? asar.write(to: asarURL)) != nil else { return }

    // Info.plist stores a sha256 of that header, keyed by archive path, under ElectronAsarIntegrity.
    let plistURL = contents.appendingPathComponent("Info.plist")
    guard let pl = NSMutableDictionary(contentsOf: plistURL),
          var integrity = pl["ElectronAsarIntegrity"] as? [String: Any],
          var appAsar = integrity["Resources/app.asar"] as? [String: Any] else { return }
    appAsar["hash"] = sha256hex(newHeader)
    integrity["Resources/app.asar"] = appAsar
    pl["ElectronAsarIntegrity"] = integrity
    guard pl.write(to: plistURL, atomically: true) else { return }

    // Newer Electron also embeds a sha256 of the whole integrity dictionary in the framework binary, in a slot
    // marked by a sentinel: sentinel(32) + used(1) + version(1) + digest(32). If a build enabled it (used=1),
    // the digest has to match or the app aborts at launch. Recompute it over the keys in sorted order.
    var hasher = SHA256()
    for key in integrity.keys.sorted() {
        guard let fi = integrity[key] as? [String: Any],
              let alg = fi["algorithm"] as? String, let h = fi["hash"] as? String else { continue }
        hasher.update(data: Data(key.utf8)); hasher.update(data: Data(alg.utf8)); hasher.update(data: Data(h.utf8))
    }
    let digest = Data(hasher.finalize())

    let versions = contents.appendingPathComponent("Frameworks/Codex Framework.framework/Versions")
    guard let dirs = try? fm.contentsOfDirectory(at: versions, includingPropertiesForKeys: nil) else { return }
    let sentinel = Data("AGbevlPCksUGKNL8TSn7wGmJEuJsXb2A".utf8)
    for dir in dirs {
        let fwBin = dir.appendingPathComponent("Codex Framework")
        guard let res = try? FileManager.default.attributesOfItem(atPath: fwBin.path), res[.type] as? FileAttributeType == .typeRegular,
              var fw = try? Data(contentsOf: fwBin), let s = fw.range(of: sentinel) else { continue }
        let used = s.upperBound
        guard used + 34 <= fw.count, fw[used] == 1 else { continue }  // used=0: build fails open, nothing to do
        fw.replaceSubrange((used + 2)..<(used + 34), with: digest)
        try? fw.write(to: fwBin)
    }
}

/// Rebuild with the same data folder (and, unless given, the same look). A new name means a new bundle:
/// the old one goes to the Trash and its favorite slot moves to the new one.
@discardableResult
func update(_ p: Profile, name: String? = nil, look: Look? = nil) throws -> URL {
    var queued = p.pending ?? [:]
    if isRunning(p.url) != nil {
        // Can't swap a running app's bundle: queue the change for its next launch.
        if let name { queued["AILName"] = name }
        if let look { queued.merge(look.plist) { $1 } }
        try (queued as NSDictionary).write(to: p.pendingURL)
        return p.url
    }
    let name = name ?? queued["AILName"] as? String ?? p.name
    let look = look ?? Look.from(p.info.merging(queued) { $1 }, name: name)
    let url = try buildProfile(source: p.source, name: name, dataDir: p.dataDir, look: look)
    try? fm.removeItem(at: p.pendingURL)
    if url.path != p.url.path {
        try fm.trashItem(at: p.url, resultingItemURL: nil)
        Favorites.replace(p.url.path, with: url.path)
    }
    return url
}

func loadProfiles() -> [Profile] {
    let urls = (try? fm.contentsOfDirectory(at: profilesDir, includingPropertiesForKeys: nil)) ?? []
    return urls.filter { $0.pathExtension == "app" && !$0.lastPathComponent.hasPrefix(".") }
        .map(Profile.init).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

/// Ordered favorite app paths, stored as newline-joined text so SwiftUI's @AppStorage can bind to it.
enum Favorites {
    static let key = "favorites"
    static func list(_ raw: String) -> [String] { raw.split(separator: "\n").map(String.init) }
    static func replace(_ old: String, with new: String) {
        let raw = UserDefaults.standard.string(forKey: key) ?? ""
        UserDefaults.standard.set(list(raw).map { $0 == old ? new : $0 }.joined(separator: "\n"), forKey: key)
    }
}

func open(_ url: URL) { NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
