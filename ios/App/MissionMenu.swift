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
    case lens, room, light, noise
    var title:String { ["ОБЪЕКТИВ","ОТДЕЛКА","СВЕТ","ПОМЕХИ"][rawValue] }
    var key:String { "look.v1.\(rawValue)" }
    var value:Float {
        get { (UserDefaults.standard.object(forKey:key) as? NSNumber)?.floatValue ?? [65,70,65,35][rawValue] }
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
    private let scenery=UIImageView()
    var hasScenery:Bool {scenery.image != nil}
    private let fade=CAGradientLayer()
    private let title=UILabel(), subtitle=UILabel()
    private let nav=UIStackView(), controls=UIStackView()
    private let dim=UIView()
    private let scroll=UIScrollView()
    override init(frame:CGRect){
        super.init(frame:frame)
        backgroundColor = .clear
        if let file=Bundle.main.url(forResource:"Convoy",withExtension:"webp"){
            scenery.image=UIImage(contentsOfFile:file.path)
        }
        scenery.contentMode = .scaleToFill
        addSubview(scenery)
        fade.colors=[UIColor.black.cgColor,UIColor(white:0.008,alpha:1).cgColor,UIColor.black.withAlphaComponent(0.4).cgColor,UIColor.black.withAlphaComponent(0.04).cgColor]
        layer.addSublayer(fade)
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
        dim.isHidden = !settings;scenery.isHidden=settings;fade.isHidden=settings
        scroll.isHidden = !settings
        title.text=settings ? "НАСТРОЙКИ" : "Я.Е.Ь.О."
        subtitle.text=settings ? "ГРАФИКА" : "НОВОГОДНЯЯ СМЕНА    /    0.4.2"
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
            nav.addArrangedSubview(link("ИГРАТЬ"){[weak self] in self?.start?(false)})
            nav.addArrangedSubview(link("РЕДАКТОР"){[weak self] in self?.start?(true)})
            nav.addArrangedSubview(link("НАСТРОЙКИ"){[weak self] in guard let self else{return};self.show(self.paused,settings:true)})
            let first=nav.arrangedSubviews.first as? UIButton
            first?.setTitleColor(.white,for:.normal)
            if let first {glow(first,.white,4)}
        }
        setNeedsLayout()
    }
    override func layoutSubviews(){
        super.layoutSubviews()
        let f=safeAreaLayoutGuide.layoutFrame,w=f.width,h=f.height,x=f.minX+w*0.062,y=f.minY
        let imageWidth=max(bounds.width,bounds.height*16/9)
        let ih=imageWidth*9/16
        scenery.frame=CGRect(x:bounds.width-imageWidth,y:(bounds.height-ih)*0.45,width:imageWidth,height:ih)
        CATransaction.begin();CATransaction.setDisableActions(true)
        fade.frame=bounds;fade.startPoint=CGPoint(x:0,y:0.5);fade.endPoint=CGPoint(x:1,y:0.5)
        let cut=1-0.415*imageWidth/max(1,bounds.width)
        fade.locations=[0,NSNumber(value:Double(max(0.12,cut))),0.7,1]
        CATransaction.commit()
        dim.frame=bounds
        let heading=min(46,h*0.125)
        title.font=huntFont(graphics ? heading : h*0.21,.black)
        title.frame=CGRect(x:x,y:y+h*0.055,width:w*0.38,height:h*(graphics ? 0.16 : 0.25))
        subtitle.font=huntFont(graphics ? heading : 16,.bold)
        subtitle.frame=graphics ? CGRect(x:f.minX+w*0.46,y:y+h*0.055,width:w*0.5,height:h*0.16) : CGRect(x:x,y:y+h*0.30,width:w*0.43,height:24)
        let nh=min(54,max(44,h*0.135))*CGFloat(nav.arrangedSubviews.count)
        nav.frame=CGRect(x:x,y:y+min(h*0.46,h-nh-6),width:w*0.34,height:nh)
        scroll.frame=CGRect(x:f.minX+w*0.46,y:y+h*0.23,width:w*0.51,height:h*0.75)
        controls.frame=CGRect(x:0,y:0,width:scroll.bounds.width-8,height:max(248,scroll.bounds.height))
        scroll.contentSize=controls.bounds.size
    }
}
