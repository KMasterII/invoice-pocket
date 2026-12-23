import SwiftUI
import AppKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main struct PocketApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    init() { umask(0o077) }

    var body: some Scene {
        Window("票夹", id: "inventory") {
            PocketRoot().frame(minWidth: 758, minHeight: 595)
        }
        .defaultSize(width: 896, height: 786)
        .windowStyle(.hiddenTitleBar)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("搜索发票") { NotificationCenter.default.post(name: .focusSearch, object: nil) }.keyboardShortcut("f")
            }
        }
    }
}

private struct PocketRoot: View {
    @AppStorage("buyerName") private var name = ""
    @AppStorage("buyerTaxID") private var code = ""
    @AppStorage("editBuyer") private var editing = false
    var body: some View {
        if let profile = BuyerProfile(name: name, taxID: code), !editing {
            Inventory(profile: profile).id(profile.taxID + ":" + profile.name)
        } else {
            BuyerForm(name: name, code: code) { value in
                name = value.name
                code = value.taxID
                editing = false
            }
        }
    }
}

private struct BuyerForm: View {
    @State var name: String
    @State var code: String
    let save: (BuyerProfile) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("设置购方信息", systemImage: "wallet.bifold").font(.title.bold())
            Text("票夹仅计入抬头、税号都匹配的发票。这些信息保存在当前 Mac，不需要邮箱就能整理本地发票。")
            TextField("购方完整名称", text: $name)
            TextField("纳税人识别号", text: $code)
            Text("税号为 15 至 20 位字母或数字。不同抬头的文件夹与历史记录相互独立，切换后保留原有文件。")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("进入票夹") {
                    if let profile = BuyerProfile(name: name, taxID: code) { save(profile) }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                .disabled(BuyerProfile(name: name, taxID: code) == nil)
            }
        }
        .textFieldStyle(.roundedBorder).controlSize(.large).frame(width: 440).padding(32)
    }
}

private struct Inventory: View {
    @StateObject private var model: Model
    init(profile: BuyerProfile) {
        _model = StateObject(wrappedValue: Model(library: .local(for: profile)))
    }
    var body: some View {
        PocketView(model: model)
            .task { model.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                if !model.busy { model.scheduleRefresh() }
            }
    }
}
