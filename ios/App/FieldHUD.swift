import UIKit

final class FieldHUD:UIView {
    let money=UILabel(), count=UILabel(), range=UILabel()
    let map=UIButton(type:.custom), light=UIButton(type:.custom)
    let aim=CAShapeLayer(),meter=CAShapeLayer(),needle=CAShapeLayer()
    let board=UIButton(type:.custom)
    let blue=UIColor(red:0.54,green:0.71,blue:1,alpha:1)
    let gold=UIColor(red:1,green:0.9,blue:0.12,alpha:1)
    private var last=""
    private var mapTime:Double = -1
    var beam=true {didSet {paintLight()}}
    override func hitTest(_ point:CGPoint,with event:UIEvent?)->UIView?{
        let v=super.hitTest(point,with:event);return v===self ? nil : v
    }
    override init(frame:CGRect){
        super.init(frame:frame)
        for l in [money,count,range] {
            l.font=huntFont(25,.heavy);l.textAlignment = .right
            l.adjustsFontSizeToFitWidth=true;l.minimumScaleFactor=0.56
            l.textColor=amber;glow(l,.black,3);addSubview(l)
        }
        range.textColor=gold;range.textAlignment = .left
        for l in [aim,meter,needle]{layer.addSublayer(l);l.fillColor=nil;l.lineWidth=1.2}
        aim.strokeColor=UIColor.white.withAlphaComponent(0.52).cgColor
        meter.strokeColor=gold.withAlphaComponent(0.65).cgColor
        needle.fillColor=gold.cgColor
        for b in [map,light] {
            addSubview(b);b.tintColor=blue
            b.layer.borderWidth=3;b.layer.borderColor=UIColor(red:0.13,green:0.26,blue:0.52,alpha:0.49).cgColor
            b.backgroundColor=UIColor(red:0.015,green:0.045,blue:0.13,alpha:0.43)
        }
        map.setImage(UIImage(systemName:"map",withConfiguration:UIImage.SymbolConfiguration(pointSize:23,weight:.bold)),for:.normal)
        map.accessibilityLabel="План комнат"
        map.addAction(UIAction{[weak self] _ in self?.board.isHidden=false},for:.touchUpInside)
        light.addAction(UIAction{[weak self] _ in self?.beam.toggle()},for:.touchUpInside)
        paintLight()
        addSubview(board);board.isHidden=true
        board.backgroundColor=UIColor(red:0.01,green:0.04,blue:0.025,alpha:0.94)
        board.layer.borderWidth=2;board.layer.borderColor=UIColor.systemGreen.cgColor
        board.accessibilityLabel="Закрыть план"
        board.addAction(UIAction{[weak self] _ in self?.board.isHidden=true},for:.touchUpInside)
    }
    required init?(coder:NSCoder){fatalError()}
    func paintLight(){
        light.accessibilityLabel=beam ? "Приглушить свет" : "Включить свет"
        light.tintColor=beam ? gold : blue
        light.layer.borderColor=light.tintColor.withAlphaComponent(0.32).cgColor
        light.backgroundColor=beam ? UIColor(red:0.49,green:0.39,blue:0,alpha:0.47) : UIColor.black.withAlphaComponent(0.45)
        let icon=beam ? "flashlight.on.fill" : "flashlight.off.fill"
        light.setImage(UIImage(systemName:icon,withConfiguration:UIImage.SymbolConfiguration(pointSize:29,weight:.bold)),for:.normal)
        light.imageView?.transform=CGAffineTransform(rotationAngle:-0.8)
        meter.isHidden = !beam;needle.isHidden = !beam
    }
    override func layoutSubviews(){
        super.layoutSubviews()
        let f=safeAreaLayoutGuide.layoutFrame
        money.frame=CGRect(x:f.maxX-249,y:f.minY+7,width:238,height:32)
        count.frame=CGRect(x:f.maxX-171,y:f.minY+39,width:160,height:25)
        count.font=huntFont(21,.bold)
        range.frame=CGRect(x:f.minX+12,y:f.minY+39,width:180,height:26)
        map.frame=CGRect(x:f.maxX-55,y:f.minY+119,width:46,height:46);map.layer.cornerRadius=23
        let r=max(27,min(36,bounds.height*0.082))
        light.bounds=CGRect(x:0,y:0,width:2*r,height:2*r)
        light.center=CGPoint(x:f.maxX-f.width*0.17,y:bounds.height*0.68)
        light.layer.cornerRadius=r
        let c=CGPoint(x:bounds.midX,y:bounds.midY)
        let p=UIBezierPath(ovalIn:CGRect(x:c.x-3,y:c.y-3,width:6,height:6))
        for s:CGFloat in [-1,1]{p.move(to:CGPoint(x:c.x+s*5,y:c.y));p.addLine(to:CGPoint(x:c.x+s*12,y:c.y))}
        aim.path=p.cgPath
        let arc=UIBezierPath(arcCenter:light.center,radius:r*1.78,startAngle:-1.94,endAngle:-0.34,clockwise:true)
        func point(_ angle:CGFloat,_ radius:CGFloat)->CGPoint{
            CGPoint(x:light.center.x+cos(angle)*radius*r,y:light.center.y+sin(angle)*radius*r)
        }
        for i in 0...20{
            let a = -1.94+CGFloat(i)*0.08
            arc.move(to:point(a,1.73));arc.addLine(to:point(a,i%5==0 ? 1.41 : 1.59))
        }
        meter.path=arc.cgPath
        let v=point(-1.94+1.6*CGFloat(Look.light.value)/100,1.78)
        needle.path=UIBezierPath(ovalIn:CGRect(x:v.x-5,y:v.y-5,width:10,height:10)).cgPath
        board.frame=f.insetBy(dx:f.width*0.19,dy:f.height*0.12)
    }
    func update(_ sum:Int,_ total:Int,_ n:Int,_ all:Int,_ metres:Float?){
        let key="\(sum) \(total) \(n) \(all)"
        if key != last {
            last=key
            func amount(_ value:Int)->String{
                let s=String(value)
                return s.count>3 ? String(s.dropLast(3))+"."+String(s.suffix(3)) : s
            }
            let a=NSMutableAttributedString()
            func part(_ text:String,_ color:UIColor,_ underline:Bool=false){
                a.append(NSAttributedString(string:text,attributes:[.foregroundColor:color,.underlineStyle:underline ? 1 : 0]))
            }
            let green=UIColor(red:0.39,green:0.72,blue:0.24,alpha:1)
            part("$",green);part(amount(sum),.white);part(" / ",.lightGray)
            part("$",green);part(amount(total),.white,true)
            money.attributedText=a;count.text="\(n) / \(all)"
        }
        range.text=metres.map{String(format:"⌖  %.1f М",$0)} ?? nil
    }
    func plan(_ polygons:[[CGPoint]],_ here:CGPoint,_ dots:[CGPoint],_ time:Double){
        guard !board.isHidden,time-mapTime>0.15,board.bounds.width>10 else{return}
        mapTime=time
        let size=board.bounds.size
        let points=polygons.flatMap{$0}+[here]
        let xs=points.map{$0.x},ys=points.map{$0.y}
        let x=xs.min() ?? 0,y=ys.min() ?? 0
        let w=max(0.1,(xs.max() ?? 0)-x),h=max(0.1,(ys.max() ?? 0)-y)
        let s=min((size.width-50)/w,(size.height-60)/h)
        func project(_ p:CGPoint)->CGPoint{CGPoint(x:size.width/2+(p.x-x-w/2)*s,y:size.height/2+(p.y-y-h/2)*s)}
        let image=UIGraphicsImageRenderer(size:size).image{ctx in
            let c=ctx.cgContext
            c.setStrokeColor(UIColor.green.withAlphaComponent(0.12).cgColor)
            for i in stride(from:0,to:Int(max(size.width,size.height)),by:16){
                let a=CGFloat(i)
                c.move(to:CGPoint(x:a,y:0));c.addLine(to:CGPoint(x:a,y:size.height))
                c.move(to:CGPoint(x:0,y:a));c.addLine(to:CGPoint(x:size.width,y:a))
            }
            c.strokePath();c.setStrokeColor(UIColor.systemGreen.cgColor);c.setLineWidth(2)
            for poly in polygons where poly.count>2 {c.addLines(between:poly.map(project));c.closePath();c.strokePath()}
            func dot(_ p:CGPoint,_ color:UIColor,_ r:CGFloat){
                let q=project(p);c.setFillColor(color.cgColor);c.fillEllipse(in:CGRect(x:q.x-r,y:q.y-r,width:2*r,height:2*r))
            }
            for d in dots {dot(d,gold,4)}
            dot(here,.white,6)
            let title=polygons.isEmpty ? "КОМНАТЫ НЕ РАЗМЕЧЕНЫ" : "ПЛАН   /   ×"
            (title as NSString).draw(at:CGPoint(x:9,y:2),withAttributes:[.font:huntFont(17),.foregroundColor:UIColor.systemGreen])
        }
        board.setImage(image,for:.normal)
    }
}