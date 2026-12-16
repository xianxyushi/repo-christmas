import UIKit

// Fixed-camera multiplane scene. Body coordinates are in pixels relative
// to (1200,200) of the supplied 2048 x 1152 menu frame.
final class ConvoyScene: UIView {
    private let stage=CALayer()
    private(set) var ready=false
    var isPlaying=true {
        didSet {
            guard isPlaying != oldValue else{return}
            if isPlaying {
                let t=stage.timeOffset
                stage.speed=1;stage.timeOffset=0;stage.beginTime=0
                stage.beginTime=stage.convertTime(CACurrentMediaTime(),from:nil)-t
            } else {
                let t=stage.convertTime(CACurrentMediaTime(),from:nil)
                stage.speed=0;stage.timeOffset=t
            }
        }
    }
    override func layoutSubviews(){
        super.layoutSubviews()
        CATransaction.begin();CATransaction.setDisableActions(true)
        let s=min(bounds.height/1152,bounds.width/1850)
        stage.position=CGPoint(x:bounds.width*0.765,y:bounds.midY)
        stage.setAffineTransform(CGAffineTransform(scaleX:s,y:s))
        CATransaction.commit()
    }
    init(){
        super.init(frame:.zero)
        isUserInteractionEnabled=false;clipsToBounds=true
        backgroundColor=UIColor(white:0.87,alpha:1)
        stage.bounds=CGRect(x:0,y:0,width:4000,height:1152)
        stage.anchorPoint=CGPoint(x:0.75,y:0.5)
        layer.addSublayer(stage)
        guard let url=Bundle.main.url(forResource:"Convoy",withExtension:"webp"),
              let source=UIImage(contentsOfFile:url.path) else{return}
        func color(_ h:Int,_ a:CGFloat=1)->UIColor {
            UIColor(red:CGFloat(h>>16)/255,green:CGFloat((h>>8)&255)/255,blue:CGFloat(h&255)/255,alpha:a)
        }
        @discardableResult func add(_ parent:CALayer,_ frame:CGRect,_ image:CGImage?=nil)->CALayer {
            let l=CALayer();l.frame=frame;l.contents=image;parent.addSublayer(l);return l
        }
        func raster(_ w:CGFloat,_ h:CGFloat,_ draw:(CGContext)->Void)->CGImage?{
            let f=UIGraphicsImageRendererFormat();f.scale=1
            return UIGraphicsImageRenderer(size:CGSize(width:w,height:h),format:f).image{draw($0.cgContext)}.cgImage
        }
        func poly(_ values:[CGFloat])->CGPath {
            let p=CGMutablePath();p.move(to:CGPoint(x:values[0],y:values[1]))
            for i in stride(from:2,to:values.count,by:2){p.addLine(to:CGPoint(x:values[i],y:values[i+1]))}
            p.closeSubpath();return p
        }
        func animate(_ l:CALayer,_ key:String,_ values:[CGFloat],_ time:Double,_ smooth:Bool=false){
            let a=CAKeyframeAnimation(keyPath:key);a.values=values;a.duration=time
            a.calculationMode=smooth ? .cubic : .linear;a.repeatCount = .infinity
            l.add(a,forKey:key)
        }
        func gradient(_ rect:CGRect,_ colors:[UIColor],_ radial:Bool=false)->CALayer{
            let l=CAGradientLayer();l.frame=rect;l.colors=colors.map{$0.cgColor}
            if radial {l.type = .radial;l.startPoint=CGPoint(x:0.5,y:0.5);l.endPoint=CGPoint(x:1,y:1)}
            stage.addSublayer(l);return l
        }
        _=gradient(stage.bounds,[color(0xf5f4ec),color(0xe4e1d6),color(0xaca59a)])
        var seed:UInt32=451
        func rand()->CGFloat {seed=1664525 &* seed &+ 1013904223;return CGFloat(seed>>16)/65536}
        // Four independent ridgelines scroll at different depths.
        for j in 0..<4 {
            let strip=raster(1200,560){c in
                let base=[0xc9c6bc,0xb6b2a7,0x99978a,0x807e71][j]
                c.setFillColor(color(base).cgColor)
                for i in 0..<240 {
                    let x=CGFloat(i*5)
                    let y=120+sin(x*CGFloat.pi/600)*58+rand()*55
                    let w=10+rand()*16
                    c.fill(CGRect(x:x,y:y+78,width:6,height:420))
                    for k in 0..<4 {
                        let top=y+CGFloat(k)*20
                        let r=w*(0.47+CGFloat(k)*0.18)
                        c.addPath(poly([x,top,x+r,top+51,x-r,top+51]));c.fillPath()
                    }
                }
            }
            let ridge=add(stage,CGRect(x:-1200,y:175+j*97,width:6000,height:560))
            for i in 0..<5 {add(ridge,CGRect(x:i*1200,y:0,width:1200,height:560),strip)}
            animate(ridge,"transform.translation.x",[0,1200],[55,32,17,9][j])
        }
        let haze=gradient(stage.bounds,[color(0xfffaf0,0),color(0xfffaf0,0.84)])
        if let g=haze as? CAGradientLayer {g.startPoint=CGPoint(x:0.52,y:0);g.endPoint=CGPoint(x:0.9,y:0)}
        _=gradient(CGRect(x:0,y:748,width:4000,height:404),[color(0x9d958b),color(0x76665f),color(0x594e4d)])
        let road=add(stage,CGRect(x:0,y:748,width:4000,height:404));road.masksToBounds=true
        func stripe(_ coords:[CGFloat],_ tint:UIColor)->CALayer{
            let l=CAShapeLayer();l.path=poly(coords);l.fillColor=tint.cgColor;road.addSublayer(l);return l
        }
        _=stripe([740,405,3370,0,3385,0,817,405],color(0xffe6b1,0.22))
        _=stripe([2820,405,3630,0,3646,0,2878,405],color(0xffdb94,0.37))
        for i in 0..<8 {
            let dash=stripe([-68,11,45,-11,75,-11,-30,11],color(0xffe5a0,0.57))
            let a=CAKeyframeAnimation(keyPath:"position")
            a.values=(0...24).map{ n -> NSValue in
                let t=CGFloat(n)/24
                let d=(1-t)/(1+t*1.5)
                return NSValue(cgPoint:CGPoint(x:3370-1860*d,y:4+445*d))
            }
            a.duration=6.4;a.timeOffset=Double(i)*0.8;a.repeatCount = .infinity
            dash.add(a,forKey:"drive")
            let scale=CABasicAnimation(keyPath:"transform.scale")
            scale.fromValue=1.6;scale.toValue=0.16;scale.duration=a.duration
            scale.timeOffset=a.timeOffset;scale.repeatCount = .infinity;dash.add(scale,forKey:"depth")
        }
        let spill=gradient(CGRect(x:1630,y:903,width:1450,height:340),[color(0xffffef),color(0xffed9e,0.66),color(0xffdf8f,0)],true)
        animate(spill,"opacity",[1,0.9,0.97,0.94,1],1.7,true)
        _=gradient(CGRect(x:2480,y:757,width:980,height:190),[color(0x33262b,0.69),color(0x42353a,0)],true)
        let truck=add(stage,CGRect(x:2590,y:200,width:820,height:720))
        animate(truck,"transform.translation.x",[0,-10,2,11,0],10,true)
        // Tires stay in contact with the road while the sprung body moves.
        func tire(_ x:CGFloat,_ y:CGFloat,_ w:CGFloat,_ h:CGFloat,_ dark:Int){
            let tire=add(truck,CGRect(x:x,y:y,width:w,height:h))
            tire.cornerRadius=w*0.39;tire.backgroundColor=color(dark).cgColor
            let hub=add(tire,CGRect(x:w*0.67,y:h*0.18,width:w*0.28,height:h*0.62))
            hub.masksToBounds=true;hub.cornerRadius=w*0.14
            hub.backgroundColor=color(0x978477,0.16).cgColor
            let rotor=add(hub,CGRect(x:0,y:0,width:h*0.62,height:h*0.62))
            rotor.position=CGPoint(x:hub.bounds.midX,y:hub.bounds.midY)
            let spindle=add(rotor,CGRect(x:0,y:h*0.25,width:h*0.62,height:h*0.12))
            spindle.backgroundColor=color(0x443938,0.31).cgColor
            animate(rotor,"transform.rotation.z",[0,-2*CGFloat.pi],0.87)
        }
        tire(28,516,105,154,0x655955)
        tire(710,483,80,150,0x756660)
        tire(628,485,102,171,0x675a55)
        tire(552,490,121,192,0x554b41)
        tire(457,514,114,192,0x504840)
        let base=raster(820,720){c in
            c.addPath(poly([110,542,460,539,452,624,347,651,284,643,129,621]))
            c.clip();source.draw(in:CGRect(x:-1200,y:-200,width:2048,height:1152))
        }
        add(truck,truck.bounds,base)
        let body=raster(820,720){c in
            c.addPath(poly([13,564,26,538,48,514,79,498,96,296,153,257,213,252,246,226,488,208,549,223,570,246,611,248,650,269,681,277,678,286,683,293,668,302,685,445,706,446,747,457,768,469,789,490,811,530,811,537,580,585,455,601,428,590,333,603,131,573,15,574]))
            c.addPath(poly([581,133,592,129,611,125,640,135,675,154,697,181,706,214,703,234,684,241,630,227,599,205]))
            c.addPath(poly([595,193,613,197,612,258,601,258,601,220,593,214]))
            c.clip()
            source.draw(in:CGRect(x:-1200,y:-200,width:2048,height:1152))
        }
        let shell=add(truck,truck.bounds,body)
        let aerial=CAShapeLayer()
        let wires=CGMutablePath()
        func wire(_ x:CGFloat,_ y:CGFloat,_ u:CGFloat,_ v:CGFloat){
            wires.move(to:CGPoint(x:x,y:y));wires.addLine(to:CGPoint(x:u,y:v))
        }
        wire(400,217,410,40);wire(581,251,593,25);wire(592,44,599,54)
        wire(599,54,601,11);wire(638,136,708,128);wire(657,148,708,128)
        wire(677,166,708,128);wire(705,211,708,128);wire(708,128,729,109)
        aerial.path=wires;aerial.strokeColor=color(0x756e66).cgColor;aerial.lineWidth=4
        shell.addSublayer(aerial)
        animate(shell,"transform.translation.y",[0,-3,1,-1,3,0],0.88,true)
        animate(shell,"transform.rotation.z",[0,0.004,-0.003,0],1.62,true)
        for (x,y,r) in [(272,334,47),(263,497,67)] {
            let lamp=CAGradientLayer();lamp.type = .radial
            lamp.frame=CGRect(x:x-r,y:y-r,width:r*2,height:r*2)
            lamp.startPoint=CGPoint(x:0.5,y:0.5);lamp.endPoint=CGPoint(x:1,y:1)
            lamp.colors=[color(0xffffd4,0.8).cgColor,color(0xffeb68,0).cgColor]
            shell.addSublayer(lamp)
            animate(lamp,"opacity",[0.62,0.87,0.71,0.84,0.62],1.7,true)
        }
        _=gradient(stage.bounds,[color(0xfff4dc,0),color(0xfff4dc,0.09),color(0xdac0ab,0.12)])
        ready=body != nil
    }
    required init?(coder:NSCoder){fatalError()}
}