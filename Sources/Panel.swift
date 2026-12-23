import SwiftUI
import AppKit

struct PocketPanel: View {
    @ObservedObject var model: Model
    let panel: Panel
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var code = ""
    @AppStorage("editBuyer") private var editing = false
    var body: some View {
        VStack(alignment:.leading,spacing:15) {
            switch panel {
            case .info:
                title("票夹使用说明","wallet.bifold")
                paragraph("下载到可用发票","默认只检查 QQ 邮箱收件箱中的未读邮件，保留未读状态。按购方抬头和税号筛选，票号相同只保留一张。原始 PDF 直接保存，完整图片发票转为 PDF。小票、取票链接、缺失关键信息的票据需人工核对。")
                paragraph("文件名与金额","按整数部分命名，例如 28.80 元存为「28元.pdf」。重名自动加序号。可用总额按票面精确到分，未做税务验真。")
                paragraph("用完后自己移走","拖动缩略图到访达，或先勾选多张再拖动其中一张。筛选时只拖走当前显示的已选项。若目标只接收副本，原件仍计入库存。已移出的票不会重新下载。")
                paragraph("文件夹同步","打开票夹、切回窗口或文件变化时自动核对。手动同步只刷新本地库存，不连接邮箱。选中发票后按空格预览，用方向键切换，再按空格或 Esc 关闭。双击缩略图可查看原票。")
                auth
                Divider()
                HStack {
                    Button("更改购方") { dismiss(); editing = true }.buttonStyle(FlatButton()).disabled(model.busy)
                    Button("也检查已读邮件…") { model.panel = .range }.buttonStyle(FlatButton()).disabled(model.busy)
                    Spacer()
                    done
                }
            case .range, .login:
                let all = panel.id == "range"
                title(all ? "检查全部可见邮件" : "检查未读邮件","envelope.open")
                if all { Text("这次也会检查已读邮件，可能下载以前已报销的旧票。已记录的票号仍会跳过。") }
                auth
                TextField("QQ 邮箱地址", text: $address).textFieldStyle(.roundedBorder)
                SecureField("16 位 IMAP 授权码", text: $code).textFieldStyle(.roundedBorder)
                HStack {
                    Spacer()
                    Button("取消"){ code = ""; dismiss() }.buttonStyle(FlatButton()).keyboardShortcut(.cancelAction)
                    Button(all ? "包含已读并下载" : "只检查未读邮件") {
                        let submitted = code
                        code = ""
                        dismiss()
                        model.download(address: address.trimmingCharacters(in: .whitespacesAndNewlines), code: submitted, includeRead: all)
                    }.buttonStyle(FlatButton(primary:true)).disabled(model.busy || code.utf8.count != 16 || address.utf8.count > 72 || !address.lowercased().hasSuffix("@qq.com"))
                }
            case .issues:
                title("未计入余额的文件","exclamationmark.triangle")
                notes(model.stock.issues)
                HStack{Button("打开文件夹",action:model.showFolder).buttonStyle(FlatButton());Spacer();done}
            case .error(let message):
                title("暂时无法完成","exclamationmark.circle")
                Text(message)
                if message.contains("授权") || message.contains("登录") { auth }
                HStack{Spacer();done}
            case .sync(let result):
                if let failure = result.failure { title("部分下载未完成","exclamationmark.triangle");Text(failure) }
                else if result.names.isEmpty { title("没有新增发票","tray") }
                else { title("已下载 \(result.names.count) 张，共 ¥\(money(result.addedCents))","checkmark.circle.fill") }
                Text("扫描 \(result.scanned) 封邮件，找到 \(result.matched) 封候选。已在库存 \(result.inStock) 张，已移出 \(result.removed) 张，另跳过 \(result.repeated) 个重复附件。").foregroundStyle(Color.quiet)
                if !result.notes.isEmpty {
                    Text("需手动核对 · \(result.notes.count) 项").font(.headline)
                    notes(result.notes)
                }
                if !result.names.isEmpty {
                    Text(result.names.prefix(6).joined(separator:"、") + (result.names.count > 6 ? " 等" : "")).font(.caption).foregroundStyle(Color.quiet)
                }
                HStack { Button("打开文件夹",action:model.showFolder).buttonStyle(FlatButton());Spacer();done }
            }
        }.font(.system(size:13)).lineSpacing(3).foregroundStyle(Color.ink)
            .padding(25).frame(width:470).background(.white).preferredColorScheme(.light)
    }
    private var auth: some View {
        paragraph("QQ 邮箱授权","如需下载，请先在 QQ 邮箱开启 IMAP。使用专用授权码，请勿输入邮箱登录密码。仅本次连接使用，不保存授权码。")
    }
    private func paragraph(_ label:String,_ text:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(label).fontWeight(.semibold)
            Text(text).foregroundStyle(Color.quiet).fixedSize(horizontal:false,vertical:true)
        }
    }
    private var done: some View {
        Button("完成"){dismiss()}.buttonStyle(FlatButton(primary:true)).keyboardShortcut(.defaultAction)
    }
    private func title(_ text:String,_ icon:String) -> some View {
        Label(text,systemImage:icon).font(.system(size:19,weight:.semibold)).foregroundStyle(Color.action)
    }
    private func notes(_ values:[String]) -> some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10) {
                ForEach(Array(values.enumerated()),id:\.offset) { index, note in
                    Text(note).fixedSize(horizontal:false,vertical:true).frame(maxWidth:.infinity,alignment:.leading)
                    if index+1 < values.count { Divider() }
                }
            }.padding(12).textSelection(.enabled)
        }.frame(height:min(CGFloat(values.count)*55+18,255)).background(Color.fog,in:RoundedRectangle(cornerRadius:9))
    }
}
