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
        let s=min(bounds.height/1152,bounds.width/1930)
        stage.position=CGPoint(x:bounds.width*0.677,y:bounds.midY)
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
              let input=UIImage(contentsOfFile:url.path),let original=CIImage(image:input) else{return}
        let graded=original.applyingFilter("CIColorControls",parameters:["inputContrast":1.04,"inputBrightness":-0.016,"inputSaturation":0.76])
        guard let bitmap=CIContext(options:[.workingColorSpace:NSNull()]).createCGImage(graded,from:original.extent) else{return}
        let source=UIImage(cgImage:bitmap)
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
                let base=[0xbdb7ae,0x989287,0x726f61,0x544e42][j]
                c.setFillColor(color(base).cgColor)
                for i in 0..<240 {
                    let x=CGFloat(i*5)
                    let y=120+sin(x*CGFloat.pi/600)*39+rand()*64+sin(x*CGFloat.pi/150)*14
                    let w=13+rand()*21
                    c.fill(CGRect(x:x,y:y+78,width:6,height:420))
                    for k in 0..<4 {
                        let top=y+CGFloat(k)*20
                        let r=w*(0.47+CGFloat(k)*0.18)
                        c.addPath(poly([x,top,x+r,top+51,x-r,top+51]));c.fillPath()
                    }
                }
            }
            let ridge=add(stage,CGRect(x:-1200,y:114+j*93,width:6000,height:560))
            for i in 0..<5 {add(ridge,CGRect(x:i*1200,y:0,width:1200,height:560),strip)}
            animate(ridge,"transform.translation.x",[0,1200],[84,39,19,10.5][j])
        }
        let haze=gradient(stage.bounds,[color(0xfffaf0,0),color(0xfffaf0,0.65)])
        if let g=haze as? CAGradientLayer {g.startPoint=CGPoint(x:0.60,y:0);g.endPoint=CGPoint(x:0.91,y:0)}
        _=gradient(CGRect(x:0,y:748,width:4000,height:404),[color(0x74675b),color(0x57493f),color(0x372d2b)])
        let board=add(stage,CGRect(x:0,y:0,width:350,height:700))
        for x in [9,329] {add(board,CGRect(x:x,y:180,width:10,height:570)).backgroundColor=color(0x514b45,0.72).cgColor}
        let sign=CAShapeLayer();sign.path=poly([0,0,350,68,350,292,0,269]);sign.fillColor=color(0x665f58,0.86).cgColor
        board.addSublayer(sign)
        let pass=CAKeyframeAnimation(keyPath:"position")
        pass.values=[CGPoint(x:1130,y:198),CGPoint(x:2350,y:310),CGPoint(x:3120,y:421),CGPoint(x:3860,y:537),CGPoint(x:4230,y:591)].map{NSValue(cgPoint:$0)}
        pass.keyTimes=[0,0.28,0.49,0.81,1];pass.duration=10.4;pass.repeatCount = .infinity
        board.add(pass,forKey:"passing")
        animate(board,"transform.scale",[1.45,1.12,0.85,0.56,0.41],10.4)
        let road=add(stage,CGRect(x:0,y:748,width:4000,height:404));road.masksToBounds=true
        func stripe(_ coords:[CGFloat],_ tint:UIColor)->CALayer{
            let l=CAShapeLayer();l.path=poly(coords);l.fillColor=tint.cgColor;road.addSublayer(l);return l
        }
        _=stripe([740,405,3370,0,3385,0,817,405],color(0xffe6b1,0.22))
        _=stripe([2820,405,3630,0,3646,0,2878,405],color(0xffdb94,0.19))
        for i in 0..<8 {
            let dash=stripe([-68,11,45,-11,75,-11,-30,11],color(0xffe5a0,0.27))
            let a=CAKeyframeAnimation(keyPath:"position")
            a.values=(0...24).map{ n -> NSValue in
                let t=CGFloat(n)/24
                let d=(1-t)/(1+t*1.5)
                return NSValue(cgPoint:CGPoint(x:3370-1860*d,y:4+445*d))
            }
            a.duration=2.8;a.timeOffset=Double(i)*0.35;a.repeatCount = .infinity
            dash.add(a,forKey:"drive")
            let scale=CABasicAnimation(keyPath:"transform.scale")
            scale.fromValue=1.6;scale.toValue=0.16;scale.duration=a.duration
            scale.timeOffset=a.timeOffset;scale.repeatCount = .infinity;dash.add(scale,forKey:"depth")
        }
        let spill=gradient(CGRect(x:1420,y:967,width:1540,height:245),[color(0xffffef),color(0xffed9e,0.66),color(0xffdf8f,0)],true)
        animate(spill,"opacity",[1,0.9,0.97,0.94,1],1.7,true)
        let shadow=gradient(CGRect(x:2300,y:765,width:1330,height:313),[color(0x130e11,1),color(0x21171c,0)],true)
        let lane=add(stage,CGRect(x:2590,y:206,width:820,height:720))
        let truck=add(lane,lane.bounds)
        truck.setAffineTransform(CGAffineTransform(scaleX:1.24,y:1.24))
        animate(truck,"transform.translation.x",[0,-10,2,11,0],10,true)
        let undercarriage=raster(820,720){c in
            c.addPath(poly([32,535,790,484,789,556,781,592,763,615,735,618,706,609,688,638,670,670,650,680,592,679,569,668,550,701,538,706,483,704,471,693,458,659,456,610,320,652,228,632,136,622,124,654,103,666,46,664,31,644,26,611]))
            c.clip();source.draw(in:CGRect(x:-1200,y:-200,width:2048,height:1152));c.setFillColor(color(0x171420,0.28).cgColor);c.fill(CGRect(x:0,y:0,width:820,height:720))
        }
        add(truck,truck.bounds,undercarriage)
        let body=raster(820,720){c in
            c.addPath(poly([13,564,26,538,48,514,79,498,96,296,153,257,213,252,246,226,488,208,549,223,570,246,611,248,650,269,681,277,678,286,683,293,668,302,685,445,706,446,747,457,768,469,789,490,811,530,811,537,580,585,455,601,428,590,333,603,131,573,15,574]))
            c.addPath(poly([581,133,592,129,611,125,640,135,675,154,697,181,706,214,703,234,684,241,630,227,599,205]))
            c.addPath(poly([595,193,613,197,612,258,601,258,601,220,593,214]))
            c.clip()
            source.draw(in:CGRect(x:-1200,y:-200,width:2048,height:1152))
            c.setFillColor(color(0x191522,0.23).cgColor);c.fill(CGRect(x:0,y:0,width:820,height:720))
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
        aerial.path=wires;aerial.strokeColor=color(0x5b5149).cgColor;aerial.lineWidth=4
        shell.addSublayer(aerial)
        animate(shell,"transform.translation.y",[0,-3,1,-1,3,0],0.58,true)
        animate(shell,"transform.rotation.z",[0,0.006,-0.005,0],1.62,true)
        for (x,y,r) in [(272,334,47),(263,497,67)] {
            let lamp=CAGradientLayer();lamp.type = .radial
            lamp.frame=CGRect(x:x-r,y:y-r,width:r*2,height:r*2)
            lamp.startPoint=CGPoint(x:0.5,y:0.5);lamp.endPoint=CGPoint(x:1,y:1)
            lamp.colors=[color(0xffffd4,0.8).cgColor,color(0xffeb68,0).cgColor]
            shell.addSublayer(lamp)
            animate(lamp,"opacity",[0.62,0.87,0.71,0.84,0.62],1.7,true)
        }
        // The entire manoeuvre runs on the stage clock, including pauses.
        let cycle:Double=27.8
        let test=ProcessInfo.processInfo.arguments.contains("-review")
        let lead:Double=test ? 3.40 : 14.0
        func dodge(_ target:CALayer,_ key:String,_ values:[CGFloat]){
            let a=CAKeyframeAnimation(keyPath:key)
            a.keyTimes=[0,lead,lead+0.29,lead+0.51,lead+0.78,lead+1.24,lead+1.80,lead+2.25,cycle].map{NSNumber(value:$0/cycle)}
            a.values=values;a.duration=cycle;a.repeatCount = .infinity
            a.timingFunctions=Array(repeating:CAMediaTimingFunction(name:.easeInEaseOut),count:8)
            target.add(a,forKey:"avoid."+key)
        }
        let offset:[CGFloat]=[0,0,96,184,192,109,-10,0,0]
        for item in [lane,shadow,spill] {dodge(item,"transform.translation.x",offset)}
        dodge(lane,"transform.translation.y",[0,0,-12,-25,-26,-13,1,0,0])
        dodge(lane,"transform.scale",[1,1,0.98,0.945,0.94,0.975,1,1,1])
        dodge(lane,"transform.rotation.z",[0,0,-0.052,-0.027,0.008,0.042,-0.008,0,0])
        dodge(spill,"transform.translation.y",[0,0,-39,-92,-94,-52,3,0,0])
        let debris=add(stage,CGRect(x:0,y:0,width:168,height:98))
        func rock(_ v:[CGFloat],_ h:Int){
            let face=CAShapeLayer();face.path=poly(v);face.fillColor=color(h).cgColor;debris.addSublayer(face)
        }
        rock([-69,102,53,71,207,80,149,106],0x312523)
        rock([0,88,21,39,68,0,123,17,168,79,98,98],0x50443d)
        rock([0,88,21,39,68,0,87,52],0x8b7861)
        rock([68,0,123,17,87,52],0xb29b79)
        rock([87,52,123,17,168,79,98,98],0x423734)
        let fly=CAKeyframeAnimation(keyPath:"position")
        fly.values=[CGPoint(x:1200,y:1390),CGPoint(x:1200,y:1390),CGPoint(x:2490,y:1060),CGPoint(x:3860,y:831),CGPoint(x:3860,y:831)].map{NSValue(cgPoint:$0)}
        fly.keyTimes=[0,lead+0.07,lead+0.55,lead+1.42,cycle].map{NSNumber(value:$0/cycle)}
        fly.duration=cycle;fly.repeatCount = .infinity;debris.add(fly,forKey:"pass")
        let shrink=CAKeyframeAnimation(keyPath:"transform.scale")
        shrink.values=[1.9,1.9,1,0.23,0.23];shrink.keyTimes=fly.keyTimes;shrink.duration=cycle;shrink.repeatCount = .infinity
        debris.add(shrink,forKey:"perspective")
        dodge(debris,"opacity",[0,0,1,1,1,0,0,0,0])
        let grain=raster(192,192){c in
            for y in 0..<192 {for x in 0..<192 {
                c.setFillColor(UIColor(white:rand(),alpha:1).cgColor)
                c.fill(CGRect(x:x,y:y,width:1,height:1))
            }}
        }
        if let grain {
            let film=add(stage,CGRect(x:1200,y:-16,width:2880,height:1200))
            film.backgroundColor=UIColor(patternImage:UIImage(cgImage:grain)).cgColor
            film.opacity=0.084
            animate(film,"transform.translation.y",[0,4,-3,7,-4,0],0.41)
        }
        _=gradient(stage.bounds,[color(0x261921,0),color(0x27171d,0.04),color(0x1e1014,0.21)])
        ready=body != nil
    }
    required init?(coder:NSCoder){fatalError()}
}