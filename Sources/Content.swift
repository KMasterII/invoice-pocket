import SwiftUI
import AppKit

struct PocketView: View {
    @ObservedObject var model: Model
    var snapshot = false
    @FocusState private var searching: Bool
    @State private var preview: PreviewSession?
    @State private var lastPickedID: String?
    @State private var hoverID: String?
    private var rows: [Ticket] { model.visible }
    private var available: Bool { model.failure == nil && !model.loading }
    private func startPreview(_ requested: String? = nil) {
        guard model.panel == nil else { return }
        searching = false
        preview = PreviewSession(visible:rows.map(\.id),checked:model.checked,
                                 last:lastPickedID,hovered:hoverID,requested:requested)
    }
    private func handlePreview(_ action: PreviewSession.Action) -> Bool {
        switch action {
        case .toggle:
            if preview != nil { preview = nil }
            else {
                guard !rows.isEmpty else { return false }
                startPreview()
            }
        case .dismiss: preview = nil
        case .back: preview?.step(-1)
        case .forward: preview?.step(1)
        }
        return true
    }
    var body: some View {
        VStack(spacing:0) {
            header.padding(.bottom,16)
            TotalPanel(model:model)
            tools.padding(.top,16).padding(.bottom,10)
            if rows.isEmpty {
                empty.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if snapshot {
                previewGrid
            } else {
                ScrollView {
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:147),spacing:12)],spacing:12) {
                        ForEach(rows) { ticket in tile(ticket) }
                    }.padding(.vertical,2)
                }
            }
            footer.padding(.top,12)
        }.padding(.horizontal,25).padding(.top,snapshot ? 10 : 26).padding(.bottom,17)
            .frame(maxWidth:.infinity,maxHeight:.infinity)
            .foregroundStyle(Color.ink).background(.white).tint(.action)
            .disabled(preview != nil)
            .allowsHitTesting(preview == nil)
            .accessibilityHidden(preview != nil)
            .background {
                if !snapshot {
                    PreviewKeys(previewing:preview != nil,blocked:model.panel != nil || searching,
                                command:handlePreview)
                }
            }
            .overlay {
                if let session = preview, let ticket = rows.first(where: { $0.id == session.current }) {
                    LargeInvoice(ticket:ticket,session:session,step:{ preview?.step($0) },close:{ preview = nil })
                        .id(ticket.digest)
                        .frame(maxWidth:.infinity,maxHeight:.infinity)
                }
            }
            .onChange(of:rows.map(\.id)) { _, ids in
                if let session = preview { preview = session.reconciled(with:ids) }
            }
            .onChange(of:model.panel?.id) { _, id in
                if id != nil { preview = nil }
            }
            .preferredColorScheme(.light)
            .sheet(item:$model.panel) { panel in PocketPanel(model:model,panel:panel) }
            .onExitCommand {
                if preview != nil { preview = nil }
                else if !model.query.isEmpty { model.query = "" }
                else { model.checked.removeAll() }
            }
            .onReceive(NotificationCenter.default.publisher(for: .focusSearch)) { _ in
                guard model.panel == nil else { return }
                preview = nil
                searching = true
            }
    }
    var previewColumns = 5
    private var previewGrid: some View {
        let items = rows
        return VStack(spacing:12) {
            ForEach(0..<3,id: \.self) { index in
                HStack(spacing:12) {
                    ForEach(items.dropFirst(index*previewColumns).prefix(previewColumns)) { ticket in tile(ticket) }
                }
            }
        }.frame(maxHeight:.infinity,alignment:.top)
    }
    private func tile(_ t: Ticket) -> some View {
        Thumbnail(ticket:t,selected:model.checked.contains(t.id),urls:model.dragURLs(for:t),
            toggle:{
                searching = false
                model.toggle(t)
                lastPickedID = model.checked.contains(t.id) ? t.id : nil
            },preview:{startPreview(t.id)},open:{model.open(t)},reveal:{model.reveal([t])},
            rescan:{model.scheduleRefresh()},snapshot:snapshot)
            .onHover { inside in
                if inside { hoverID = t.id }
                else if hoverID == t.id { hoverID = nil }
            }
    }
    private var header: some View {
        HStack(spacing:10) {
            Image(systemName:"wallet.bifold.fill").font(.system(size:21,weight:.medium)).foregroundStyle(Color.action)
            Text("票夹").font(.system(size:22,weight:.semibold))
            Spacer()
            Button { model.panel = .info } label: {
                Image(systemName:"info.circle").font(.system(size:16)).foregroundStyle(Color.quiet).frame(width:28,height:32)
            }.buttonStyle(.plain).help("同步范围、授权与使用说明").disabled(model.syncing)
            Button(action:model.showFolder) {
                Label("打开文件夹",systemImage:"folder")
            }.buttonStyle(FlatButton()).keyboardShortcut("o")
            Button { model.panel = .login } label: {
                HStack(spacing:7) {
                    if model.syncing { ProgressView().controlSize(.small).colorScheme(.dark) }
                    else { Image(systemName:"arrow.down.to.line").fontWeight(.semibold) }
                    Text(model.syncing ? model.progress : "从邮箱下载")
                }
            }.buttonStyle(FlatButton(primary:true)).disabled(!available || model.syncing)
                .keyboardShortcut("d").help("只读检查 QQ 邮箱中的未读邮件，按票号去重")
        }
    }
    private var tools: some View {
        HStack(spacing:10) {
            Text("我的发票").font(.system(size:17,weight:.semibold))
            let displayed = Set(rows.map(\.id))
            let count = model.checked.intersection(displayed).count
            Button { searching = false; lastPickedID = nil; model.toggleAll() } label: {
                HStack(spacing:5) {
                    Mark(on:count>0,mixed:count>0 && count<displayed.count)
                    Text("全选").font(.system(size:12.5)).foregroundStyle(Color.quiet)
                }.frame(height:32).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(rows.isEmpty).help("全选或取消当前结果")
                .accessibilityValue(count==0 ? "未选" : count==displayed.count ? "全选" : "部分选中")
            if !model.query.isEmpty {
                Text("\(rows.count) 张").font(.system(size:12)).foregroundStyle(Color.quiet)
            }
            if !model.stock.issues.isEmpty {
                Button { model.panel = .issues } label:{
                    Label("\(model.stock.issues.count) 项需核对", systemImage:"exclamationmark.triangle")
                        .font(.system(size:12)).foregroundStyle(Color.caution)
                }.buttonStyle(.plain).disabled(model.syncing)
            }
            Spacer()
            HStack(spacing:7) {
                Image(systemName:"magnifyingglass").foregroundStyle(Color.quiet)
                if snapshot {
                    Text("搜索金额或票号").foregroundStyle(Color.quiet).frame(maxWidth:.infinity,alignment:.leading)
                } else {
                    TextField("搜索金额或票号",text:$model.query).textFieldStyle(.plain)
                        .focused($searching).accessibilityLabel("搜索发票")
                    if !model.query.isEmpty {
                        Button { model.query = "" } label: { Image(systemName:"xmark.circle.fill").foregroundStyle(Color.quiet) }.buttonStyle(.plain)
                    }
                }
            }.font(.system(size:12.5)).padding(.horizontal,10).frame(width:185,height:32)
                .background(Color.fog,in:RoundedRectangle(cornerRadius:8))
                .overlay(RoundedRectangle(cornerRadius:8).stroke(searching ? Color.action : .clear))
            if snapshot { sortLabel }
            else {
                Menu {
                    Picker("排序",selection:$model.order) {
                        ForEach(Order.allCases,id:\.self) { sort in Text(sort.rawValue).tag(sort) }
                    }.pickerStyle(.inline)
                } label: { sortLabel }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
        }
    }
    private var sortLabel: some View {
        HStack(spacing:6) {
            Image(systemName:"arrow.up.arrow.down").font(.system(size:11))
            Text(model.order.rawValue)
            Image(systemName:"chevron.down").font(.system(size:9,weight:.semibold))
        }.font(.system(size:12.5)).padding(.horizontal,10).frame(height:30)
            .overlay(RoundedRectangle(cornerRadius:8).stroke(Color.line))
    }
    private var empty: some View {
        VStack(spacing:11) {
            if model.loading || model.completedAt == nil { ProgressView().controlSize(.small); Text("正在核对本地发票…") }
            else if let error = model.failure {
                Image(systemName:"folder.badge.questionmark").font(.title2)
                Text(error).multilineTextAlignment(.center)
                Button("重新检查",action:model.manualRefresh).buttonStyle(FlatButton())
            } else if !model.query.isEmpty {
                Text("没有匹配的发票")
                Button("清空搜索") { model.query = "" }.buttonStyle(FlatButton())
            } else {
                Image(systemName:"tray").font(.title)
                Text("还没有可用发票").font(.headline)
                Text("将 PDF 放入「打开文件夹」中显示的目录，或从邮箱下载。")
            }
        }.foregroundStyle(Color.quiet).font(.system(size:13)).padding()
    }
    @ViewBuilder private var footer: some View {
        HStack(spacing:8) {
            if model.checked.isEmpty {
                Image(systemName:"hand.draw").foregroundStyle(Color.action)
                Text("空格预览 · 拖到访达 · 双击打开原票")
                Spacer()
                if let date = model.stock.lastSync {
                    let stamp = date.formatted(.dateTime.month(.twoDigits).day(.twoDigits).hour().minute().locale(Locale(identifier:"zh_CN")))
                    Text("上次检查邮箱  \(stamp)")
                } else { Text("邮箱仅在点击下载时检查") }
                if let result = model.lastSummary {
                    Button("查看结果"){ model.panel = .sync(result) }.buttonStyle(.plain).foregroundStyle(Color.action).disabled(model.syncing)
                }
            } else {
                Text("已选 \(model.checked.count) 张")
                Text("¥"+money(model.selectedCents)).font(.system(size:17,weight:.semibold,design:.rounded)).foregroundStyle(Color.action)
                if model.query.isEmpty {
                    Text("空格预览 · 拖动已选票可一起拖出").padding(.leading,8)
                } else {
                    let count = model.checked.subtracting(rows.map(\.id)).count
                    if count>0 { Text("含 \(count) 张隐藏项，拖动仅限可见项") }
                }
                Spacer()
                Button("取消选择"){model.checked.removeAll()}.buttonStyle(.plain).padding(.trailing,6)
                Button {model.reveal(model.selection)} label:{Label("在访达中选中",systemImage:"folder")}
                    .buttonStyle(FlatButton(primary:true)).help("只定位文件，由你自行移走")
            }
        }.font(.system(size:12.5)).foregroundStyle(Color.quiet).frame(height:34)
    }
}
extension Notification.Name {
    static let focusSearch = Notification.Name("PocketFocusSearch")
}
