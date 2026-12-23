import SwiftUI

extension Color {
    init(rgb: Int) {
        self.init(.sRGB,red:Double((rgb>>16)&255)/255,green:Double((rgb>>8)&255)/255,blue:Double(rgb&255)/255,opacity:1)
    }
    static let ink = Color(rgb:0x1F252E)
    static let action = Color(rgb:0x0B57D0)
    static let actionInk = Color(rgb:0x073374)
    static let quiet = Color(rgb:0x4A5667)
    static let line = Color(rgb:0xCBD5E2)
    static let fog = Color(rgb:0xF0F4FA)
    static let hover = Color(rgb:0xE7EEFC)
    static let selected = Color(rgb:0xD3E5FF)
    static let success = Color(rgb:0x12743C)
    static let caution = Color(rgb:0x874B09)
    static let problem = Color(rgb:0xB3261E)
    static let border = Color(rgb:0x66778C)
    static let lightBlue = Color(rgb:0xEAF3FF)
    static let sky = Color(rgb:0xC7DFFF)
    static let brandBlue = Color(rgb:0x4285F4)
    static let brandYellow = Color(rgb:0xFBBC04)
    static let brandGreen = Color(rgb:0x34A853)
    static let brandRed = Color(rgb:0xEA4335)
}

struct FlatButton: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size:13,weight:.medium))
            .foregroundStyle(primary ? Color.white : Color.action)
            .padding(.horizontal,14).frame(height:36)
            .background(primary ? Color.action : .white,in:Capsule())
            .overlay(Capsule().stroke(primary ? .clear : Color.line,lineWidth:1))
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.5 : configuration.isPressed ? 0.72 : 1)
    }
}

struct Mark: View {
    let on: Bool
    var mixed = false
    var body: some View {
        RoundedRectangle(cornerRadius:4)
            .fill(on || mixed ? Color.action : .white)
            .overlay(RoundedRectangle(cornerRadius:4).stroke(on || mixed ? .clear : Color.border,lineWidth:1.2))
            .overlay { if on || mixed {
                Image(systemName:mixed ? "minus" : "checkmark").font(.system(size:10,weight:.bold)).foregroundStyle(.white)
            } }
            .frame(width:15,height:15)
    }
}

// The illustration uses the same receipt and brass clasp as the app icon.
struct Receipt: Shape {
    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to:CGPoint(x:0,y:r.height))
        p.addLine(to:CGPoint(x:0,y:0))
        for n in 0..<10 {
            let dx = r.width/10
            p.addLine(to:CGPoint(x:(CGFloat(n)+0.5)*dx,y:4))
            p.addLine(to:CGPoint(x:CGFloat(n+1)*dx,y:0))
        }
        p.addLine(to:CGPoint(x:r.width,y:r.height))
        p.closeSubpath()
        return p
    }
}

struct Wallet: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius:16)
                .fill(Color.action).frame(width:134,height:76)
                .rotationEffect(.degrees(-6)).offset(x:1,y:20)
            Receipt().fill(Color.brandGreen).frame(width:82,height:90)
                .rotationEffect(.degrees(15)).offset(x:11,y:2)
            Receipt().fill(Color.brandRed).frame(width:75,height:86)
                .rotationEffect(.degrees(-23)).offset(x:-17,y:7)
            Receipt().fill(Color.white).frame(width:80,height:104)
                .overlay(alignment:.topLeading) {
                    VStack(alignment:.leading,spacing:6) {
                        HStack(spacing:9) {
                            Text("¥").font(.system(size:23,weight:.bold,design:.rounded)).foregroundStyle(Color.action)
                            VStack(alignment:.leading,spacing:5) {
                                Capsule().fill(Color.brandBlue.opacity(0.7)).frame(width:29,height:3)
                                Capsule().fill(Color.sky).frame(width:20,height:3)
                            }
                        }
                        Rectangle().fill(Color.selected).frame(width:55,height:1.5)
                        Capsule().fill(Color.sky).frame(width:44,height:3)
                        Capsule().fill(Color.sky).frame(width:50,height:3)
                    }.padding(.top,12).padding(.leading,13)
                }
                .rotationEffect(.degrees(-12)).offset(x:-13,y:0)
                .shadow(color:.action.opacity(0.12),radius:3,x:1,y:2)
            RoundedRectangle(cornerRadius:15)
                .fill(LinearGradient(colors:[Color.brandBlue,Color.action],startPoint:.topLeading,endPoint:.bottomTrailing))
                .overlay(RoundedRectangle(cornerRadius:15).stroke(.white.opacity(0.35),lineWidth:1))
                .frame(width:141,height:78)
                .overlay(alignment:.trailing) {
                    Capsule().fill(Color.actionInk).frame(width:43,height:28)
                        .overlay(alignment:.leading) {
                            Circle().fill(Color.brandYellow).frame(width:11,height:11)
                                .overlay(Circle().stroke(.white.opacity(0.65),lineWidth:1)).padding(.leading,9)
                        }.offset(x:4)
                }
                .rotationEffect(.degrees(-6)).offset(y:51)
        }.frame(width:160,height:128)
    }
}

struct TotalPanel: View {
    @ObservedObject var model: Model
    private var stock: Stock { model.stock }
    private var placeholder: Bool { model.failure != nil || (model.loading && stock.tickets.isEmpty) }
    private var status: (String, Color, String) {
        let type = model.lastUpdate.rawValue
        if model.loading || model.completedAt == nil { return ("arrow.triangle.2.circlepath",.action,"正在同步文件夹…") }
        if model.failure != nil { return ("xmark.circle.fill",.problem,"文件夹"+type+"失败") }
        if !stock.issues.isEmpty { return ("exclamationmark.triangle.fill",.caution,type+"完成，有文件待核对") }
        return ("checkmark.circle.fill",.success,"文件夹"+type+"成功")
    }
    private func stamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier:"zh_CN")
        f.dateFormat = "MM/dd HH:mm:ss"
        return f.string(from:date)
    }
    private var syncLine: some View {
        HStack(spacing:6) {
            Image(systemName:status.0).foregroundStyle(status.1).accessibilityHidden(true)
            Text(status.2)
            if let date = model.completedAt, !model.loading {
                Text(stamp(date)).monospacedDigit().foregroundStyle(Color.quiet)
            }
            Color.border.opacity(0.55).frame(width:1,height:13).padding(.horizontal,4)
            Button(action:model.manualRefresh) {
                Label("手动同步",systemImage:"arrow.clockwise")
                    .font(.system(size:12.5,weight:.semibold))
                    .foregroundStyle(Color.action).frame(minHeight:28).contentShape(Rectangle())
            }.buttonStyle(.plain).keyboardShortcut("r").disabled(model.busy)
                .opacity(model.busy ? 0.5 : 1)
                .help("重新读取可用发票文件夹，不连接邮箱  ⌘R")
        }.font(.system(size:12.5)).lineLimit(1).minimumScaleFactor(0.85)
        .help(model.lastSuccess.map { "上次完整同步成功  "+stamp($0) } ?? "打开应用及文件变化时自动同步")
    }
    var body: some View {
        ZStack(alignment:.trailing) {
            LinearGradient(colors:[Color.lightBlue,Color.sky],startPoint:.leading,endPoint:.trailing)
            ZStack {
                ForEach(0..<6,id:\.self) { n in
                    Circle().stroke(.white.opacity(0.52-Double(n)*0.045),lineWidth:1.2)
                        .frame(width:CGFloat(203+n*49),height:CGFloat(203+n*49))
                }
                Wallet().offset(y:8)
                Image(systemName:"sparkle").font(.system(size:21)).foregroundStyle(.white).offset(x:-98,y:-26)
                Image(systemName:"sparkle").font(.system(size:13)).foregroundStyle(Color.action.opacity(0.4)).offset(x:70,y:-39)
            }.frame(width:260,height:138).accessibilityHidden(true)
            VStack(alignment:.leading,spacing:4) {
                HStack(spacing:9) {
                    Text("可用发票总额").font(.system(size:14,weight:.medium))
                    if !placeholder {
                        Text("\(stock.tickets.count) 张").font(.system(size:12,weight:.semibold))
                            .foregroundStyle(Color.action).padding(.horizontal,9).padding(.vertical,3)
                            .background(Color.white.opacity(0.76),in:Capsule())
                    }
                }
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    Text("¥").font(.system(size:27,weight:.medium,design:.rounded))
                    Text(placeholder ? "—" : money(stock.cents)).font(.system(size:43,weight:.semibold,design:.rounded)).monospacedDigit()
                }.lineLimit(1).minimumScaleFactor(0.65)
                syncLine
            }.foregroundStyle(Color.actionInk).frame(maxWidth:.infinity,alignment:.leading)
                .padding(.leading,26).padding(.trailing,183)
        }.frame(height:138).clipShape(RoundedRectangle(cornerRadius:17,style:.continuous))
    }
}

