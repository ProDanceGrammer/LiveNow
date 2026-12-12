import UIKit
import UniformTypeIdentifiers

/// LiveNow's Share Extension: pictures (Photos, screenshots, any app) and
/// bank statements (CSV / XLSX / XLS) shared to LiveNow. It copies them onto a
/// named pasteboard (shared by the apps of one team, no App Group needed) and
/// opens LiveNow with a `livenow-share://` link; the app's livenow_clipboard
/// plugin reads and clears the pasteboard. When iOS does not open the app, the
/// items wait there until LiveNow next comes to the front.
/// The names below must match LivenowClipboardPlugin.swift.
@objc(ShareViewController)
class ShareViewController: UIViewController {
  private static let boardName = UIPasteboard.Name("io.livenow.share")
  private static let maxImages = 20
  private static let maxImageBytes = 30 * 1024 * 1024
  private static let maxFileBytes = 5 * 1024 * 1024
  private static let statementTypes = [
    "public.comma-separated-values-text",
    "public.delimited-values-text",
    "org.openxmlformats.spreadsheetml.sheet",
    "com.microsoft.excel.xls",
  ]

  private let label = UILabel()
  private var started = false

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = UIColor.systemBackground.withAlphaComponent(0.92)
    label.text = "Sending to LiveNow…"
    label.textAlignment = .center
    label.numberOfLines = 0
    label.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(label)
    NSLayoutConstraint.activate([
      label.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      label.centerYAnchor.constraint(equalTo: view.centerYAnchor),
      label.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
      label.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24),
    ])
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    guard !started else { return }
    started = true
    Task { await run() }
  }

  @MainActor
  private func run() async {
    let providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? [])
      .flatMap { $0.attachments ?? [] }
    var items: [[String: Any]] = []
    var images = 0
    for p in providers {
      if let file = await loadStatement(p) {
        items.append(Self.item(kind: "file", name: file.name, data: file.data))
      } else if images < Self.maxImages, let data = await loadImage(p) {
        images += 1
        items.append(Self.item(kind: "image", name: "picture\(images).jpg", data: data))
      }
    }
    guard !items.isEmpty else {
      // The offered types, so a screenshot of this message tells what failed.
      let types = Set(providers.flatMap { $0.registeredTypeIdentifiers })
        .sorted().joined(separator: ", ")
      finish(after: 4, text: "Nothing LiveNow can read here.\n(\(types.isEmpty ? "no items" : types))")
      return
    }
    let board = UIPasteboard(name: Self.boardName, create: true)
    board?.setItems(items, options: [.localOnly: true])
    if openHostApp() {
      finish(after: 0.3, text: nil)
    } else {
      finish(after: 1.5, text: "Saved. Open LiveNow to choose a chat.")
    }
  }

  private static func item(kind: String, name: String, data: Data) -> [String: Any] {
    [
      "io.livenow.share.kind": Data(kind.utf8),
      "io.livenow.share.name": Data(name.utf8),
      "io.livenow.share.data": data,
    ]
  }

  private func finish(after seconds: Double, text: String?) {
    if let text { label.text = text }
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
      self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }
  }

  /// Opens LiveNow from the extension through the responder chain. An
  /// extension must be built with APPLICATION_EXTENSION_API_ONLY = YES, where
  /// `UIApplication.open` is unavailable at compile time, so the call goes
  /// through the Objective-C runtime (`openURL:options:completionHandler:`).
  private func openHostApp() -> Bool {
    guard let url = URL(string: "livenow-share://incoming") else { return false }
    let selector = NSSelectorFromString("openURL:options:completionHandler:")
    typealias OpenFn = @convention(c) (
      AnyObject, Selector, NSURL, NSDictionary, (@convention(block) (Bool) -> Void)?
    ) -> Void
    var responder: UIResponder? = self
    while let r = responder {
      if r is UIApplication, r.responds(to: selector) {
        let open = unsafeBitCast(r.method(for: selector), to: OpenFn.self)
        open(r, selector, url as NSURL, NSDictionary(), nil)
        return true
      }
      responder = r.next
    }
    return false
  }

  // MARK: - Loading

  private func loadStatement(_ p: NSItemProvider) async -> (name: String, data: Data)? {
    for type in Self.statementTypes where p.hasItemConformingToTypeIdentifier(type) {
      if let file = await loadFile(p, type: type), file.data.count <= Self.maxFileBytes {
        return file
      }
    }
    if p.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier),
       let file = await loadFile(p, type: UTType.fileURL.identifier),
       ["csv", "xlsx", "xls"].contains((file.name as NSString).pathExtension.lowercased()),
       file.data.count <= Self.maxFileBytes {
      return file
    }
    return nil
  }

  /// A copy of the shared file with its name.
  private func loadFile(_ p: NSItemProvider, type: String) async -> (name: String, data: Data)? {
    await withCheckedContinuation { cont in
      p.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
        guard let url, let data = try? Data(contentsOf: url) else {
          cont.resume(returning: nil)
          return
        }
        cont.resume(returning: (url.lastPathComponent, data))
      }
    }
  }

  /// A shared picture as JPEG or PNG bytes (HEIC and the rest re-encoded).
  /// Photos offer image data; the screenshot editor offers only a UIImage
  /// object (`com.apple.uikit.image`), other apps a file URL: all are tried.
  private func loadImage(_ p: NSItemProvider) async -> Data? {
    if p.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
      let data: Data? = await withCheckedContinuation { cont in
        p.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
          cont.resume(returning: data)
        }
      }
      if let data, data.count <= Self.maxImageBytes, let out = Self.jpegOrPng(data) {
        return out
      }
    }
    if p.canLoadObject(ofClass: UIImage.self) {
      let object: UIImage? = await withCheckedContinuation { cont in
        p.loadObject(ofClass: UIImage.self) { obj, _ in cont.resume(returning: obj as? UIImage) }
      }
      if let jpeg = object?.jpegData(compressionQuality: 0.92) { return jpeg }
    }
    // Last resort: whatever each registered type hands over.
    for type in p.registeredTypeIdentifiers {
      let item: NSSecureCoding? = await withCheckedContinuation { cont in
        p.loadItem(forTypeIdentifier: type, options: nil) { item, _ in
          cont.resume(returning: item)
        }
      }
      if let image = item as? UIImage, let jpeg = image.jpegData(compressionQuality: 0.92) {
        return jpeg
      }
      if let data = item as? Data, data.count <= Self.maxImageBytes,
         let out = Self.jpegOrPng(data) {
        return out
      }
      if let url = item as? URL, url.isFileURL,
         let data = try? Data(contentsOf: url), data.count <= Self.maxImageBytes,
         let out = Self.jpegOrPng(data) {
        return out
      }
    }
    return nil
  }

  private static func jpegOrPng(_ data: Data) -> Data? {
    let head = [UInt8](data.prefix(4))
    if head.count >= 3, head[0] == 0xFF, head[1] == 0xD8, head[2] == 0xFF { return data }
    if head.count == 4, head == [0x89, 0x50, 0x4E, 0x47] { return data }
    return UIImage(data: data)?.jpegData(compressionQuality: 0.92)
  }
}
