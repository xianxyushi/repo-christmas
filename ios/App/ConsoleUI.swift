import UIKit

let amber = UIColor(red:1,green:0.73,blue:0.20,alpha:1)
let consoleInk = UIColor(red:0.055,green:0.064,blue:0.062,alpha:1)
private let plate = UIColor(red:0.12,green:0.14,blue:0.13,alpha:1)

func consoleKey(_ title:String, selected:Bool = false, action:@escaping ()->Void) -> UIButton {
    let b = UIButton(type:.custom)
    b.setTitle(title,for:.normal)
    b.titleLabel?.font = .monospacedSystemFont(ofSize:14,weight:.semibold)
    b.titleLabel?.adjustsFontSizeToFitWidth = true
    b.setTitleColor(selected ? consoleInk : .white,for:.normal)
    b.backgroundColor = selected ? amber : plate
    b.layer.borderWidth = 1
    b.layer.borderColor = amber.withAlphaComponent(0.35).cgColor
    b.addAction(UIAction { _ in action() },for:.touchUpInside)
    return b
}
final class ConsoleTabs: UIControl {
    private var keys:[UIButton] = []
    var selectedSegmentIndex = 0 { didSet { paint() } }
    init(items:[String]) {
        super.init(frame:.zero)
        let bar = UIStackView()
        bar.distribution = .fillEqually; bar.spacing = 2
        addSubview(bar); bar.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([bar.leadingAnchor.constraint(equalTo:leadingAnchor),bar.topAnchor.constraint(equalTo:topAnchor),bar.trailingAnchor.constraint(equalTo:trailingAnchor),bar.bottomAnchor.constraint(equalTo:bottomAnchor)])
        for (i,title) in items.enumerated() {
            let key = consoleKey(title) { [weak self] in self?.selectedSegmentIndex = i; self?.sendActions(for:.valueChanged) }
            keys.append(key); bar.addArrangedSubview(key)
        }
        paint()
    }
    private func paint() {
        for (i,b) in keys.enumerated() {
            b.backgroundColor = i == selectedSegmentIndex ? amber : plate
            b.setTitleColor(i == selectedSegmentIndex ? consoleInk : .white,for:.normal)
        }
    }
    override var intrinsicContentSize:CGSize { CGSize(width:200,height:38) }
    required init?(coder:NSCoder){ fatalError() }
}

struct ConsoleAction {
    let title:String
    let style:UIAlertAction.Style
    let handler:((ConsoleAction)->Void)?
    init(title:String,style:UIAlertAction.Style,handler:((ConsoleAction)->Void)? = nil){
        self.title=title; self.style=style; self.handler=handler
    }
}
final class ConsoleDialog:UIViewController {
    var message:String?
    var actions:[ConsoleAction] = []
    var fields:[(String,Int)] = []
    var limit = 999999
    var onValues:(([Int])->Void)?
    private var values:[String] = []
    private var fieldKeys:[UIButton] = []
    private var selected = 0
    private var replaceValue = true
    private let detail = UILabel()
    init(title:String,message:String?,preferredStyle:UIAlertController.Style = .alert){
        self.message=message
        super.init(nibName:nil,bundle:nil); self.title=title
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
    }
    required init?(coder:NSCoder){ fatalError() }
    func addAction(_ action:ConsoleAction){actions.append(action)}
    private func column(_ spacing:CGFloat=6)->UIStackView {
        let s=UIStackView(); s.axis = .vertical; s.spacing=spacing; return s
    }
    override func viewDidLoad(){
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.65)
        let panel = column(8)
        panel.backgroundColor = consoleInk; panel.layer.borderColor = amber.cgColor; panel.layer.borderWidth=1
        panel.isLayoutMarginsRelativeArrangement=true
        panel.directionalLayoutMargins = .init(top:12,leading:16,bottom:12,trailing:16)
        panel.translatesAutoresizingMaskIntoConstraints=false;view.addSubview(panel)
        let safe=view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([panel.centerXAnchor.constraint(equalTo:safe.centerXAnchor),panel.centerYAnchor.constraint(equalTo:safe.centerYAnchor),panel.widthAnchor.constraint(equalTo:safe.widthAnchor,multiplier:0.85),panel.heightAnchor.constraint(equalTo:safe.heightAnchor,multiplier:0.94)])
        let header=UILabel();header.text=title?.uppercased();header.textColor=amber
        header.font = .monospacedSystemFont(ofSize:20,weight:.bold);panel.addArrangedSubview(header)
        detail.text=message;detail.numberOfLines=2;detail.textColor = .lightGray;detail.font = .systemFont(ofSize:13);panel.addArrangedSubview(detail)
        if !fields.isEmpty { buildNumbers(panel); return }
        let scroll=UIScrollView(), list=column()
        panel.addArrangedSubview(scroll);scroll.addSubview(list);list.translatesAutoresizingMaskIntoConstraints=false
        let g=scroll.contentLayoutGuide
        NSLayoutConstraint.activate([list.leadingAnchor.constraint(equalTo:g.leadingAnchor),list.trailingAnchor.constraint(equalTo:g.trailingAnchor),list.topAnchor.constraint(equalTo:g.topAnchor),list.bottomAnchor.constraint(equalTo:g.bottomAnchor),list.widthAnchor.constraint(equalTo:scroll.frameLayoutGuide.widthAnchor)])
        for a in actions {
            let b=consoleKey(a.title){[weak self] in self?.dismiss(animated:false){a.handler?(a)}}
            b.heightAnchor.constraint(equalToConstant:42).isActive=true
            if a.style == .destructive {b.setTitleColor(.systemOrange,for:.normal)}
            if a.style == .cancel {panel.addArrangedSubview(b)} else {list.addArrangedSubview(b)}
        }
    }
    private func buildNumbers(_ panel:UIStackView){
        let body=UIStackView();body.spacing=16;body.distribution = .fillEqually;panel.addArrangedSubview(body)
        let labels=column(), pad=column(3);pad.distribution = .fillEqually
        body.addArrangedSubview(labels);body.addArrangedSubview(pad)
        values=fields.map{String($0.1)}
        for i in fields.indices {
            let b=consoleKey(""){[weak self] in self?.selected=i;self?.replaceValue=true;self?.paintFields()}
            b.heightAnchor.constraint(greaterThanOrEqualToConstant:36).isActive=true
            fieldKeys.append(b);labels.addArrangedSubview(b)
        }
        labels.addArrangedSubview(UIView())
        for row in [["1","2","3"],["4","5","6"],["7","8","9"],["Стереть","0","⌫"]] {
            let line=UIStackView();line.spacing=3;line.distribution = .fillEqually;pad.addArrangedSubview(line)
            for key in row {line.addArrangedSubview(consoleKey(key){[weak self] in self?.enter(key)})}
        }
        let footer=UIStackView();footer.spacing=8;footer.distribution = .fillEqually;panel.addArrangedSubview(footer)
        footer.addArrangedSubview(consoleKey("Отмена"){[weak self] in self?.dismiss(animated:false)})
        footer.addArrangedSubview(consoleKey("Применить",selected:true){[weak self] in
            guard let self=self else{return}
            let numbers=self.values.compactMap(Int.init)
            guard numbers.count == self.fields.count,numbers.allSatisfy({(1...self.limit).contains($0)}) else {
                self.detail.text="Введите для каждого поля число от 1 до \(self.limit).";return
            }
            self.dismiss(animated:false){self.onValues?(numbers)}
        })
        footer.heightAnchor.constraint(equalToConstant:40).isActive=true;paintFields()
    }
    private func enter(_ key:String){
        if key == "Стереть"{values[selected]=""}
        else if key == "⌫"{if !values[selected].isEmpty{values[selected].removeLast()}}
        else if replaceValue{values[selected]=key}
        else if values[selected].count < 6{values[selected]+=key}
        replaceValue=false;paintFields()
    }
    private func paintFields(){
        for (i,b) in fieldKeys.enumerated(){
            let unit=fields[i].0 == "Цена" ? " $" : " см"
            b.setTitle("\(fields[i].0)   \(values[i].isEmpty ? "—" : values[i])\(unit)",for:.normal)
            b.setTitleColor(i == selected ? amber : .white,for:.normal)
            b.layer.borderColor=(i == selected ? amber : UIColor.darkGray).cgColor
        }
    }
}

extension ConsoleTabs {
    func inventoryIcons(_ names:[String]){
        for (i,key) in keys.enumerated() where i < names.count {
            let text = key.title(for:.normal) ?? ""
            let image = UIImage(named:names[i])?.preparingThumbnail(of:CGSize(width:31,height:31))
            var config=UIButton.Configuration.plain()
            config.title=text;config.image=image;config.imagePlacement = .top;config.imagePadding=1
            config.contentInsets = .init(top:3,leading:1,bottom:3,trailing:1)
            config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { a in
                var b=a;b.font = .systemFont(ofSize:12,weight:.heavy);return b
            }
            key.configuration=config
            key.layer.borderWidth=2
            key.configurationUpdateHandler={ [weak self] b in
                let selected = self?.selectedSegmentIndex == i
                b.configuration?.baseForegroundColor = selected ? consoleInk : .white
                b.layer.borderColor=(selected ? amber : UIColor.darkGray).cgColor
            }
        }
    }
}

final class TabletBezel:UIView {
    override init(frame:CGRect){super.init(frame:frame);isOpaque=false;backgroundColor = .clear;contentMode = .redraw}
    required init?(coder:NSCoder){fatalError()}
    override func draw(_ rect:CGRect){
        guard let c=UIGraphicsGetCurrentContext() else{return}
        let w=bounds.width,h=bounds.height
        func chamfer(_ inset:CGFloat,_ corner:CGFloat)->UIBezierPath{
            let p=UIBezierPath()
            let points=[CGPoint(x:inset+corner,y:inset),CGPoint(x:w-inset-corner,y:inset),CGPoint(x:w-inset,y:inset+corner),CGPoint(x:w-inset,y:h-inset-corner),CGPoint(x:w-inset-corner,y:h-inset),CGPoint(x:inset+corner,y:h-inset),CGPoint(x:inset,y:h-inset-corner),CGPoint(x:inset,y:inset+corner)]
            p.move(to:points[0]);points.dropFirst().forEach{p.addLine(to:$0)};p.close();return p
        }
        let shell=UIBezierPath(rect:bounds);shell.append(chamfer(7,18));shell.usesEvenOddFillRule=true
        UIColor(white:0.095,alpha:1).setFill();shell.fill()
        let rim=chamfer(6,18);rim.lineWidth=2;UIColor(white:0.28,alpha:1).setStroke();rim.stroke()
        let inner=chamfer(9,17);inner.lineWidth=3;UIColor.black.withAlphaComponent(0.75).setStroke();inner.stroke()
        for x in [CGFloat(10),w-10] {for y in [CGFloat(10),h-10]{
            let head=CGRect(x:x-4,y:y-4,width:8,height:8)
            c.setFillColor(UIColor.darkGray.cgColor);c.fillEllipse(in:head)
            c.setStrokeColor(UIColor.black.cgColor);c.setLineWidth(1.6);c.move(to:CGPoint(x:x-2,y:y+2));c.addLine(to:CGPoint(x:x+2,y:y-2));c.strokePath()
        }}
        let pts=[CGPoint(x:w*0.42,y:0),CGPoint(x:w*0.58,y:0),CGPoint(x:w*0.565,y:17),CGPoint(x:w*0.435,y:17)]
        let tab=UIBezierPath();tab.move(to:pts[0]);pts.dropFirst().forEach{tab.addLine(to:$0)};tab.close();consoleInk.setFill();tab.fill()
        let name="R.E.P.O." as NSString
        let attrs:[NSAttributedString.Key:Any]=[.font:UIFont(name:"PerfectDOSVGA437",size:13) ?? UIFont.monospacedSystemFont(ofSize:12,weight:.bold),.foregroundColor:amber]
        name.draw(at:CGPoint(x:(w-name.size(withAttributes:attrs).width)/2,y:2),withAttributes:attrs)
    }
}
