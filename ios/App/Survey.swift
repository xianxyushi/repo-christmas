import UIKit
import ARKit
import CoreImage

enum CameraRate {
    static func select(_ config:ARWorldTrackingConfiguration){
        let formats=ARWorldTrackingConfiguration.supportedVideoFormats.filter{$0.framesPerSecond==60}
        if let best=formats.min(by:{abs($0.imageResolution.width-1920)<abs($1.imageResolution.width-1920)}) {
            config.videoFormat=best
        }
    }
}

final class FrameMeter: UILabel {
    private var start:Double=0, last:Double = -1, shown:Double=0
    private var frames=0, presentations=0, gaps=0
    func present(_ t:Double){
        guard !isHidden,t>start,t>shown else{return}
        if shown>0,t-shown>0.025 {gaps+=1}
        shown=t;presentations+=1
    }
    func update(_ frame:ARFrame?,metal:Bool,enabled:Bool){
        let now=CACurrentMediaTime()
        if !enabled || isHidden || now-start>3 {
            frames=0;presentations=0;gaps=0;shown=0;start=now;text="  FPS …"
        }
        isHidden = !enabled
        guard enabled else{return}
        if let frame, frame.timestamp != last {frames+=1;last=frame.timestamp}
        let elapsed=now-start
        guard elapsed>=1 else{return}
        let camera=Int((Double(frames)/elapsed).rounded())
        let screen=Int((Double(presentations)/elapsed).rounded())
        let gpu=metal ? "Metal \(screen)  >25мс \(gaps)" : "Metal —"
        text="  Камера \(camera)   \(gpu)  "
        textColor = (camera>=59 && metal && screen>=59 && gaps==0) ? .green : .yellow
        start=now;frames=0;presentations=0;gaps=0
    }
}

final class Survey: UIView {
    private let worker=DispatchQueue(label:"quest.survey",qos:.utility)
    private let ci=CIContext(options:[.cacheIntermediates:false])
    private let info=UILabel(), action=UIButton(type:.custom), back=UIButton(type:.custom)
    private var dir:URL?
    private var writing=false, recording=false
    private var count=0
    private var nextCaptureTime:TimeInterval=0
    private var last:simd_float4x4?
    private var tracking=false
    var exit:(()->Void)?
    override init(frame:CGRect){
        super.init(frame:frame)
        for b in [action,back] {
            b.backgroundColor=UIColor.black.withAlphaComponent(0.82)
            b.titleLabel?.font=huntFont(22,.bold);b.setTitleColor(.systemYellow,for:.normal)
            addSubview(b)
        }
        info.font=huntFont(19);info.textColor = .white;info.numberOfLines=2
        info.backgroundColor=UIColor.black.withAlphaComponent(0.76)
        info.textAlignment = .center;info.adjustsFontSizeToFitWidth=true;addSubview(info)
        back.setTitle("НАЗАД",for:.normal)
        action.setTitle("НАЧАТЬ",for:.normal)
        info.text="СЪЁМКА КОМНАТЫ\nМедленно пройдите вдоль стен. Снимки останутся на телефоне."
        action.addAction(UIAction{[weak self] _ in self?.toggle()},for:.touchUpInside)
        back.addAction(UIAction{[weak self] _ in self?.exit?()},for:.touchUpInside)
    }
    required init?(coder:NSCoder){fatalError()}
    override func layoutSubviews(){
        super.layoutSubviews()
        let f=safeAreaLayoutGuide.layoutFrame
        info.frame=CGRect(x:f.minX+12,y:f.minY+10,width:f.width-24,height:58)
        back.frame=CGRect(x:f.minX+12,y:f.maxY-64,width:108,height:52)
        action.frame=CGRect(x:f.maxX-176,y:f.maxY-64,width:164,height:52)
    }
    private func toggle(){
        if recording {stop();return}
        do {
            let root=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
            let name="Scan-"+String(UUID().uuidString.prefix(8))
            let path=root.appendingPathComponent(String(name))
            try FileManager.default.createDirectory(at:path,withIntermediateDirectories:false)
            dir=path;recording=true;back.isHidden=true
            action.setTitle("ЗАВЕРШИТЬ",for:.normal)
            info.text="Жду устойчивой привязки…"
        }catch{ info.text=error.localizedDescription }
    }
    func stop(){
        guard recording else{return}
        recording=false;action.isHidden=true;info.text="Сохраняю…"
        if !writing {done()}
    }
    private func done(){
        back.isHidden=false
        info.text="Сохранено кадров · \(count)\nФайлы → На iPhone → Я.Е.Ь.О. → \(dir?.lastPathComponent ?? "")"
    }
    func sample(_ frame:ARFrame?){
        guard recording,!writing,let dir else{return}
        guard let frame,case .normal=frame.camera.trackingState else{
            if tracking {info.text="ПАУЗА · вернитесь к знакомому участку";tracking=false}
            return
        }
        if !tracking {tracking=true;info.text="Кадров · \(count)     Медленно двигайтесь в сторону"}
        guard frame.timestamp>=nextCaptureTime else{return}
        let m=frame.camera.transform
        if let last,simd_distance(last.columns.3,m.columns.3)<0.075,
           simd_dot(last.columns.2,m.columns.2)>0.995 {return}
        let buffer=frame.capturedImage, k=frame.camera.intrinsics
        let cols=[m.columns.0,m.columns.1,m.columns.2,m.columns.3].flatMap{[$0.x,$0.y,$0.z,$0.w]}
        let intrinsics=[k.columns.0.x,k.columns.1.y,k.columns.2.x,k.columns.2.y]
        let stamp=frame.timestamp
        var points=[[Float]]()
        if let cloud=frame.rawFeaturePoints {
            points=cloud.points.prefix(900).map{[$0.x,$0.y,$0.z]}
        }
        let features=points
        let path=dir.appendingPathComponent(String(format:"%05d",count+1))
        writing=true;nextCaptureTime=stamp+0.32;last=m
        worker.async { [self] in
            do {
                try autoreleasepool {
                    let img=CIImage(cvPixelBuffer:buffer)
                    let data:[String:Any]=["version":1,"time":stamp,"c2w":cols,"k":intrinsics,
                        "width":CVPixelBufferGetWidth(buffer),"height":CVPixelBufferGetHeight(buffer),"points":features]
                    let json=try JSONSerialization.data(withJSONObject:data)
                    try ci.writeJPEGRepresentation(of:img,to:path.appendingPathExtension("jpg"),colorSpace:CGColorSpaceCreateDeviceRGB())
                    try json.write(to:path.appendingPathExtension("json"),options:.atomic)
                }
                DispatchQueue.main.async { [self] in
                    writing=false;count+=1
                    if !recording {done()}
                    else if count>=360 {stop()}
                    else {info.text="Кадров · \(count)     Медленно двигайтесь в сторону"}
                }
            }catch{
                DispatchQueue.main.async { [self] in
                    writing=false;stop();done()
                    info.text="Запись остановлена · \(count) кадров\n"+error.localizedDescription
                }
            }
        }
    }
}
