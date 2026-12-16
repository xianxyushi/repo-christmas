import UIKit

let lineBlue = UIColor(red:0.11,green:0.35,blue:0.79,alpha:0.92)
func huntFont(_ size:CGFloat,_ weight:UIFont.Weight = .medium)->UIFont {
    UIFont.systemFont(ofSize:size,weight:weight,width:.compressed)
}
func glow(_ v:UIView,_ tint:UIColor,_ radius:CGFloat = 6) {
    v.layer.shadowColor=tint.cgColor
    v.layer.shadowRadius=radius
    v.layer.shadowOffset = .zero
    v.layer.shadowOpacity=0.68
}

enum Look:Int,CaseIterable {
    case lens, grade, light, noise
    var title:String { ["ОБЪЕКТИВ","ЦВЕТ","СВЕТ","ПОМЕХИ"][rawValue] }
    var key:String { "look.v1.\(rawValue)" }
    var value:Float {
        get { (UserDefaults.standard.object(forKey:key) as? NSNumber)?.floatValue ?? [65,48,65,35][rawValue] }
        nonmutating set { UserDefaults.standard.set(newValue,forKey:key) }
    }
}

private final class Meter:UIControl {
    let option:Look
    let name=UILabel(),value=UILabel(),track=UIView(),bar=UIView()
    init(_ option:Look) {
        self.option=option
        super.init(frame:.zero)
        layer.borderWidth=1.5;layer.borderColor=lineBlue.cgColor
        backgroundColor=UIColor.black.withAlphaComponent(0.65)
        name.text=option.title;name.textColor = .white;name.font=huntFont(21)
        name.adjustsFontSizeToFitWidth=true
        track.backgroundColor=UIColor(red:0.15,green:0.24,blue:0.37,alpha:1)
        bar.backgroundColor=amber
        value.textAlignment = .center;value.font=huntFont(19,.bold);value.textColor = .white
        glow(value,.black,2)
        for v in [name,track,bar,value] as [UIView]{addSubview(v);v.isUserInteractionEnabled=false}
        for (i,s) in ["‹","›"].enumerated(){
            let b=UIButton(type:.custom);b.setTitle(s,for:.normal);b.titleLabel?.font=huntFont(32)
            b.tag=10+i;addSubview(b)
            b.addAction(UIAction{[weak self] _ in self?.set(option.value+(i==0 ? -5 : 5))},for:.touchUpInside)
        }
        accessibilityLabel=option.title
    }
    required init?(coder:NSCoder){fatalError()}
    override func layoutSubviews(){
        super.layoutSubviews()
        let w=bounds.width,h=bounds.height,x=floor(w*0.32)
        name.frame=CGRect(x:9,y:0,width:x-9,height:h)
        viewWithTag(10)?.frame=CGRect(x:x,y:0,width:44,height:h)
        viewWithTag(11)?.frame=CGRect(x:w-44,y:0,width:44,height:h)
        track.frame=CGRect(x:x+44,y:h*0.2,width:w-x-88,height:h*0.6)
        value.frame=track.frame;value.text=String(Int(option.value))
        var fill=track.frame.insetBy(dx:3,dy:3);fill.size.width *= CGFloat(option.value/100)
        bar.frame=fill
    }
    func set(_ n:Float){option.value=min(100,max(0,n.rounded()));setNeedsLayout()}
    func slide(_ t:UITouch){set(100*Float((t.location(in:self).x-track.frame.minX)/max(1,track.frame.width)))}
    override func beginTracking(_ touch:UITouch,with event:UIEvent?)->Bool{
        guard track.frame.insetBy(dx:0,dy:-20).contains(touch.location(in:self)) else{return false}
        slide(touch);return true
    }
    override func continueTracking(_ touch:UITouch,with event:UIEvent?)->Bool{slide(touch);return true}
}

final class MissionMenu:UIView {
    var start:((Bool)->Void)?
    var resume:(()->Void)?
    private(set) var nativeCamera=UserDefaults.standard.bool(forKey:"camera.native")
    private func cameraTitle()->String { nativeCamera ? "КАМЕРА · БЕЗ ЭФФЕКТОВ" : "КАМЕРА · АВТО" }
    private var paused=false
    private var graphics=false
    private let scenery=ConvoyScene()
    private let mark=UIImageView()
    private func setupMark(){
        guard let url=Bundle.main.url(forResource:"Convoy",withExtension:"webp"),
              let source=UIImage(contentsOfFile:url.path) else{return}
        let f=UIGraphicsImageRendererFormat();f.scale=1
        mark.image=UIGraphicsImageRenderer(size:CGSize(width:1024,height:180),format:f).image{ctx in
            let c=ctx.cgContext
            c.translateBy(x:-154,y:-108)
            c.scaleBy(x:2,y:2)
            func shape(_ v:[CGFloat]){
                c.move(to:CGPoint(x:v[0],y:v[1]))
                for i in stride(from:2,to:v.count,by:2){c.addLine(to:CGPoint(x:v[i],y:v[i+1]))}
                c.closePath()
            }
            shape([89,81,94,66,156,64,164,66,168,79])
            shape([82,141,86,96,164,94,162,100,146,109,161,140,140,140,116,111,105,111,102,141])
            shape([214,77,215,63,295,61,292,76])
            shape([209,137,211,93,294,91,291,105,232,106,231,123,292,122,290,137])
            shape([342,74,345,60,417,59,424,62,426,73])
            shape([340,135,341,90,425,89,421,103,361,104,360,135])
            shape([464,73,468,62,475,58,539,58,548,62,549,72])
            shape([463,88,484,88,484,119,529,119,529,87,549,87,549,125,542,135,473,135,463,126])
            for (x,y) in [(176,123),(308,121),(430,119),(566,118)] {c.addRect(CGRect(x:x,y:y,width:17,height:17))}
            c.saveGState();c.clip()
            let frame=CGRect(x:0,y:0,width:1024,height:576)
            source.draw(in:frame)
            c.restoreGState()
            func patch(_ area:CGRect,_ dx:CGFloat,_ dy:CGFloat,_ sx:CGFloat,_ sy:CGFloat){
                c.saveGState();c.clip(to:area);c.translateBy(x:dx,y:dy);c.scaleBy(x:sx,y:sy)
                source.draw(in:frame);c.restoreGState()
            }
            // Mirror the R, including the split crown. Form Ь with a closed lower bowl.
            c.clear(CGRect(x:80,y:61,width:91,height:82))
            c.saveGState()
            shape([169,81,164,66,102,64,94,66,90,79])
            shape([169,141,165,96,87,94,89,100,105,109,90,140,110,140,135,111,146,111,149,141])
            c.clip();c.translateBy(x:251,y:0);c.scaleBy(x:-1,y:1);source.draw(in:frame);c.restoreGState()
            c.clear(CGRect(x:337,y:86,width:90,height:51))
            patch(CGRect(x:341,y:89,width:20,height:46),0,224,1,-1)
            patch(CGRect(x:342,y:122,width:81,height:13),0,225,1,-1)
            patch(CGRect(x:359,y:102,width:63,height:11),0,13,1,1)
            patch(CGRect(x:405,y:107,width:18,height:21),-124,0,1,1)
        }
        mark.contentMode = .scaleAspectFit;addSubview(mark);glow(mark,.black,5)
    }
    override var isHidden:Bool {didSet {scenery.isPlaying = !isHidden && !graphics && !paused}}
    var hasScenery:Bool {scenery.ready}
    private let fade=CAGradientLayer()
    private let title=UILabel(), subtitle=UILabel()
    private let nav=UIStackView(), controls=UIStackView()
    private let dim=UIView()
    private let scroll=UIScrollView()
    override init(frame:CGRect){
        super.init(frame:frame)
        backgroundColor = .clear
        addSubview(scenery)
        fade.colors=[UIColor.black.cgColor,UIColor(white:0.008,alpha:1).cgColor,UIColor.black.withAlphaComponent(0.4).cgColor,UIColor.black.withAlphaComponent(0.04).cgColor]
        layer.addSublayer(fade);setupMark()
        dim.backgroundColor=UIColor.black.withAlphaComponent(0.89);addSubview(dim)
        for l in [title,subtitle] {
            l.textColor=amber;l.adjustsFontSizeToFitWidth=true;l.minimumScaleFactor=0.42
            glow(l,amber,10);addSubview(l)
        }
        nav.axis = .vertical;nav.distribution = .fillEqually;addSubview(nav)
        addSubview(scroll);scroll.addSubview(controls)
        controls.axis = .vertical;controls.spacing=7;controls.distribution = .fillEqually
        for opt in Look.allCases {controls.addArrangedSubview(Meter(opt))}
        controls.addArrangedSubview(link("СБРОСИТЬ НАСТРОЙКИ"){[weak self] in
            self?.nativeCamera=false
            UserDefaults.standard.removeObject(forKey:"camera.native")
            (self?.nav.arrangedSubviews.first as? UIButton)?.setTitle(self?.cameraTitle(),for:.normal)
            for opt in Look.allCases {UserDefaults.standard.removeObject(forKey:opt.key)}
            self?.controls.arrangedSubviews.forEach{$0.setNeedsLayout()}
        })
        show(false)
    }
    required init?(coder:NSCoder){fatalError()}
    private func link(_ s:String,_ action:@escaping ()->Void)->UIButton{
        let b=UIButton(type:.custom)
        b.contentHorizontalAlignment = .leading
        b.setTitle(s,for:.normal);b.titleLabel?.font=huntFont(24)
        b.titleLabel?.adjustsFontSizeToFitWidth=true
        b.setTitleColor(UIColor(white:0.74,alpha:1),for:.normal)
        b.setTitleColor(amber,for:.highlighted)
        b.addAction(UIAction{_ in action()},for:.touchUpInside)
        return b
    }
    func show(_ pause:Bool,settings:Bool=false){
        paused=pause;graphics=settings;isHidden=false
        dim.isHidden = !settings && !pause;dim.backgroundColor=UIColor.black.withAlphaComponent(settings ? 0.89 : 0.78)
        scenery.isHidden=settings || pause;scenery.isPlaying = !settings && !pause;fade.isHidden=settings || pause
        mark.isHidden=pause || settings;title.isHidden = !mark.isHidden && mark.image != nil
        subtitle.isHidden=pause && !settings
        scroll.isHidden = !settings
        title.text=settings ? "НАСТРОЙКИ" : (pause ? "МЕНЮ" : "Я.Е.Ь.О.")
        subtitle.text=settings ? "ГРАФИКА" : "НОВОГОДНЯЯ СМЕНА    /    0.5.3"
        nav.arrangedSubviews.forEach{$0.removeFromSuperview()}
        if settings {
            let item=link(cameraTitle()){[weak self] in
                guard let self else{return}
                self.nativeCamera.toggle()
                UserDefaults.standard.set(self.nativeCamera,forKey:"camera.native")
                (self.nav.arrangedSubviews.first as? UIButton)?.setTitle(self.cameraTitle(),for:.normal)
            }
            item.setTitleColor(amber,for:.normal)
            nav.addArrangedSubview(item)
            nav.addArrangedSubview(link("НАЗАД"){[weak self] in guard let self else{return};self.show(self.paused)})
        } else {
            if pause {nav.addArrangedSubview(link("ПРОДОЛЖИТЬ"){[weak self] in self?.resume?()})}
            if !pause {nav.addArrangedSubview(link("ИГРАТЬ"){[weak self] in self?.start?(false)})}
            nav.addArrangedSubview(link("РЕДАКТОР"){[weak self] in self?.start?(true)})
            nav.addArrangedSubview(link("НАСТРОЙКИ"){[weak self] in guard let self else{return};self.show(self.paused,settings:true)})
            if pause {nav.addArrangedSubview(link("ГЛАВНОЕ МЕНЮ"){[weak self] in self?.show(false)})}
            let first=nav.arrangedSubviews.first as? UIButton
            first?.setTitleColor(.white,for:.normal)
            if let first {glow(first,.white,4)}
        }
        setNeedsLayout()
    }
    override func layoutSubviews(){
        super.layoutSubviews()
        let f=safeAreaLayoutGuide.layoutFrame,w=f.width,h=f.height,x=f.minX+w*0.062,y=f.minY
        scenery.frame=bounds
        CATransaction.begin();CATransaction.setDisableActions(true)
        fade.frame=bounds;fade.startPoint=CGPoint(x:0,y:0.5);fade.endPoint=CGPoint(x:1,y:0.5)
        fade.locations=[0,0.12,0.43,0.65]
        CATransaction.commit()
        dim.frame=bounds
        mark.frame=CGRect(x:x,y:y+h*0.08,width:min(w*0.50,h*1.14),height:h*0.21)
        let heading=min(46,h*0.125)
        title.font=huntFont(graphics || paused ? heading : h*0.21,.black)
        title.frame=CGRect(x:paused && !graphics ? x+w*0.13 : x,y:y+h*0.055,width:w*0.38,height:h*(graphics ? 0.16 : 0.25))
        subtitle.font=huntFont(graphics ? heading : 16,.bold)
        subtitle.frame=graphics ? CGRect(x:f.minX+w*0.46,y:y+h*0.055,width:w*0.5,height:h*0.16) : CGRect(x:x,y:y+h*0.30,width:w*0.43,height:24)
        let nh=min(54,max(44,h*0.135))*CGFloat(nav.arrangedSubviews.count)
        nav.frame=CGRect(x:paused && !graphics ? x+w*0.13 : x,y:y+min(h*(paused ? 0.32 : 0.42),h-nh-6),width:w*0.34,height:nh)
        scroll.frame=CGRect(x:f.minX+w*0.46,y:y+h*0.23,width:w*0.51,height:h*0.75)
        controls.frame=CGRect(x:0,y:0,width:scroll.bounds.width-8,height:max(248,scroll.bounds.height))
        scroll.contentSize=controls.bounds.size
    }
}
