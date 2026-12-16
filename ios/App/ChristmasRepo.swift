import UIKit
import ARKit
import SceneKit
import simd

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        guard let scene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: scene)
        window.rootViewController = HuntController()
        window.makeKeyAndVisible()
        self.window = window
    }
}

private struct FloorPoint: Codable {
    let x: Float
    let z: Float

    init(_ point: SIMD3<Float>) {
        x = point.x
        z = point.z
    }
}

private struct Passage: Codable {
    let center: FloorPoint
    let width: Float
    let height: Float
    var xz: SIMD2<Float> { SIMD2(center.x, center.z) }
}

private struct Room: Codable {
    let id: UUID
    let name: String
    let floorY: Float?
    let polygon: [FloorPoint]

    var passages: [Passage]? = nil

    func wallHit(_ origin: SIMD2<Float>, _ direction: SIMD2<Float>) -> (SIMD2<Float>,SIMD2<Float>)? {
        var best: Float = 8
        var hit: (SIMD2<Float>, SIMD2<Float>)?
        for i in polygon.indices {
            let a=polygon[i], b=polygon[(i+1)%polygon.count]
            let edge=SIMD2(b.x-a.x,b.z-a.z), start=SIMD2(a.x,a.z)-origin
            let det=direction.x*edge.y-direction.y*edge.x
            guard abs(det)>0.00001 else {continue}
            let t=(start.x*edge.y-start.y*edge.x)/det
            let f=(start.x*direction.y-start.y*direction.x)/det
            if t>0.01 && t<best && f>=0 && f<=1 {
                best=t;hit=(origin+t*direction,simd_normalize(edge))
            }
        }
        return hit
    }

    func contains(_ point: FloorPoint) -> Bool {
        guard polygon.count >= 3, let last = polygon.last else { return false }
        var inside = false
        var previous = last
        for current in polygon {
            if (current.z > point.z) != (previous.z > point.z) {
                let crossing = current.x + (previous.x - current.x)
                    * (point.z - current.z) / (previous.z - current.z)
                if point.x < crossing { inside.toggle() }
            }
            previous = current
        }
        return inside
    }
}

private struct Cache: Codable {
    let id: UUID
    let name: String
    var anchorID: UUID
    var roomID: UUID?
    var price: Int?
    var size: SIMD3<Float>
}

private struct SavedLevel: Codable {
    var version = 1
    var hunt: HuntSetup?
    let worldMap: Data
    let rooms: [Room]
    let caches: [Cache]
}

private enum Adjustment: Int, CaseIterable {
    case distance, horizontal, vertical, width, height, depth

    var label: String {
        switch self {
        case .distance: return "Дальность"
        case .horizontal: return "Вбок"
        case .vertical: return "Вверх"
        case .width: return "Ширина"
        case .height: return "Высота"
        case .depth: return "Глубина"
        }
    }

    var range: ClosedRange<Float> {
        switch self {
        case .distance: return 0.10...1.50
        case .horizontal, .vertical: return -1.5...1.5
        case .width, .height, .depth: return 0.01...0.40
        }
    }

    func clamp(_ value: Float) -> Float {
        min(max(value, range.lowerBound), range.upperBound)
    }

    var changesPosition: Bool { rawValue < Self.width.rawValue }
}

final class HuntController: UIViewController, ARSessionDelegate {
    private var alignment:AlignmentSession?
    private let alignButton=UIButton(type:.custom)
    private let cartVision=CartVision()
    private var cartVisible=false
    private let figureFinder = FigureFinder()
    private let imageContext = CIContext()
    private let photoWorker=DispatchQueue(label:"quest.camera.photo",qos:.userInitiated)
    private var nativeCamera=false
    private var lastUIUpdate:TimeInterval=0
    private var hunt = HuntSetup()
    private let collector = GiftCollector()
    private var capture: CapturePlan?
    private let captureGuide = UIView()
    private let shoot = UIButton(type: .system)
    private let huntControls = UIStackView()
    private let giftMenu = UIButton(type: .system)
    private let cartMenu = UIButton(type: .system)
    private var badges: [String: UILabel] = [:]
    private var referenceImages = Set<ARReferenceImage>()
    private let lens = ScannerLens()
    private let menu = MissionMenu(frame:.zero)
    private let hud=FieldHUD(frame:.zero)
    private var gearTop:NSLayoutConstraint!
    private let gear = UIButton(type:.custom)
    private var style = Look.allCases.map { $0.value }
    private var survey:Survey?
    private let meter=FrameMeter()
    private func startSurvey(){
        guard survey==nil,!busy else{return}
        lens.stop()
        let panel=Survey(frame:view.bounds)
        panel.autoresizingMask=[.flexibleWidth,.flexibleHeight]
        film.path=nil;outline.path=nil;preview.path=nil
        for badge in badges.values {badge.isHidden=true}
        menu.isHidden=true
        view.bringSubviewToFront(camera)
        view.addSubview(panel);survey=panel
        panel.exit={ [weak self] in
            guard let self else{return}
            self.survey?.removeFromSuperview();self.survey=nil
            self.view.sendSubviewToBack(self.camera)
            self.view.bringSubviewToFront(self.menu)
            self.menu.show(false,settings:true)
        }
    }
    private func closeMenu() {
        lens.onPresent=nil
        if menu.meter {
            lens.onPresent={ [weak self] t in self?.meter.present(t) }
            view.bringSubviewToFront(meter)
        }
        style=Look.allCases.map { $0.value }
        hud.setNeedsLayout()
        nativeCamera=menu.nativeCamera
        lens.retry()
        menu.isHidden=true
    }
    @objc private func pauseHunt(){
        guard !busy, capture == nil, alignment == nil else{return}
        lens.stop()
        view.bringSubviewToFront(menu)
        menu.show(true)
    }
    private let toolsDock = UIStackView()
    private var baseMap: Data?
    private var baseAnchors = Set<UUID>()
    private var usingBackup = false
    private var trackedBoxes=Set<UUID>()
    private var liveFrames = UIBezierPath()
    private let camera = ARSCNView()
    private let film=CAShapeLayer()
    private var highlights=UIBezierPath()
    private let outline = CAShapeLayer()
    private let preview = CAShapeLayer()
    private let crosshair = UILabel()
    private let state = UILabel()
    private let hint = UILabel()
    private let panel = UIStackView()
    private let cacheControls = UIStackView()
    private let roomControls = UIStackView()
    private let modeButton=UIButton(type:.custom), adjustButton=UIButton(type:.custom)
    private let adjustments=UIStackView(), roomActions=UIStackView()
    private let newCache=UIButton(type:.custom), parameter=UIButton(type:.custom)
    private var modes=[UIButton]()
    private var startedEditing=false
    private var tool=0
    private let toolNames=["Тайники","Комнаты","Сбор"]
    private let setting = ConsoleTabs(items: ["Дал.", "Вбок", "Вверх", "Шир.", "Выс.", "Глуб."])
    private let slider = UISlider()
    private let sliderLabel = UILabel()
    private let editor = UIButton(type: .system)
    private let place = UIButton(type: .system)
    private let choose = UIButton(type: .system)
    private let assign = UIButton(type: .system)
    private let floorButton = UIButton(type: .system)
    private let corner = UIButton(type: .system)
    private let smaller=UIButton(type:.custom), larger=UIButton(type:.custom)
    private let roomList = UIButton(type: .system)
    private var selectedRoomID: UUID?
    private var selectedRoom: Room? { rooms.first { $0.id == selectedRoomID } }
    private var drawingRoom = true
    private static let defaultSize = SIMD3<Float>(repeating: 0.08)
    private let finishRoom = UIButton(type: .system)
    private let undo = UIButton(type: .system)
    private let save = UIButton(type: .system)

    private var rooms: [Room] = []
    private var caches: [Cache] = []
    private var draft: [SIMD3<Float>] = []
    private var floorHeight: Float?
    private var selectedID: UUID?
    private var placing = true
    private var distance: Float = 0.8
    private var horizontal: Float = 0
    private var vertical: Float = 0
    private var boxSize = HuntController.defaultSize
    private var activeRoom: UUID?
    private var candidateRoom: UUID?
    private var candidateSince: TimeInterval = 0
    private var restoring = false
    private var busy = false
    private var failed = false
    private var dirty = false
    private var clock: CADisplayLink?

    private var editorVisible: Bool { !panel.isHidden }
    private var editingRooms: Bool { editorVisible && tool == 1 }
    private var selectedIndex: Int? { caches.firstIndex { $0.id == selectedID } }
    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var levelFile: URL { documents.appendingPathComponent("apartment.quest") }
    private var oldMapFile: URL { documents.appendingPathComponent("apartment.worldmap") }
    private var adjustment: Adjustment {
        Adjustment(rawValue: setting.selectedSegmentIndex) ?? .distance
    }

    override var prefersStatusBarHidden:Bool { true }
    override var prefersHomeIndicatorAutoHidden:Bool { true }
    override func viewDidLoad() {
        super.viewDidLoad()
        camera.frame = view.bounds
        camera.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        camera.preferredFramesPerSecond=60
        camera.antialiasingMode = .none
        camera.scene = SCNScene()
        camera.automaticallyUpdatesLighting = false
        camera.session.delegate = self
        camera.session.delegateQueue = .main
        view.addSubview(camera)
        if lens.available { lens.frame = camera.bounds; lens.autoresizingMask = [.flexibleWidth,.flexibleHeight]; camera.addSubview(lens) }

        film.fillColor=UIColor(red:1,green:0.83,blue:0.015,alpha:0.24).cgColor
        camera.layer.addSublayer(film)
        for (layer, color) in [(outline, UIColor.systemYellow), (preview, UIColor.cyan)] {
            layer.fillColor = UIColor.clear.cgColor
            layer.strokeColor = color.cgColor
            layer.lineWidth = 3
            camera.layer.addSublayer(layer)
        }
        outline.shadowColor = amber.cgColor; outline.shadowRadius=3; outline.shadowOpacity=0.7;outline.shadowOffset = .zero
        preview.lineDashPattern = [5, 3]
        buildControls()
        captureGuide.layer.borderWidth = 2
        captureGuide.layer.borderColor = UIColor.systemYellow.cgColor
        captureGuide.isUserInteractionEnabled = false
        view.addSubview(captureGuide)
        button(shoot, "Снять", #selector(takeReference))
        view.addSubview(shoot)
        captureGuide.isHidden = true
        shoot.isHidden = true
        menu.frame=view.bounds;menu.autoresizingMask=[.flexibleWidth,.flexibleHeight]
        view.addSubview(menu)
        meter.isHidden=true;meter.font=huntFont(16,.bold)
        meter.backgroundColor=UIColor.black.withAlphaComponent(0.75)
        meter.textAlignment = .center
        meter.isUserInteractionEnabled=false
        meter.translatesAutoresizingMaskIntoConstraints=false
        view.addSubview(meter)
        NSLayoutConstraint.activate([meter.centerXAnchor.constraint(equalTo:view.centerXAnchor),
            meter.topAnchor.constraint(equalTo:view.safeAreaLayoutGuide.topAnchor,constant:4),
            meter.heightAnchor.constraint(equalToConstant:24),meter.widthAnchor.constraint(equalToConstant:230)])
        menu.survey={ [weak self] in self?.startSurvey() }
        menu.resume={ [weak self] in self?.closeMenu() }
        menu.start={ [weak self] edit in
            guard let self else{return}
            if edit != self.editorVisible {self.toggleEditor()}
            self.closeMenu()
        }
        #if targetEnvironment(simulator)
        if let n=ProcessInfo.processInfo.arguments.firstIndex(of:"-review"),ProcessInfo.processInfo.arguments.count>n+1 {
            let mode=ProcessInfo.processInfo.arguments[n+1]
            if mode=="menu" {
                let checks=reviewRoomChecks()
                let pickup=reviewPickup()
                let cameraChecks=ScannerLens.stalled(since:1,now:1.36) && !ScannerLens.stalled(since:1,now:1.03)
                let reportCamera=cameraChecks ? "pass" : "fail"
                let report = "Pickup: \(pickup), Camera timeout: \(reportCamera), Rooms: \(checks), GPU: \(lens.device != nil), Metal: \(lens.available), background: \(menu.hasScenery)"
                try? report.write(to:documents.appendingPathComponent("render.txt"),atomically:true,encoding:.utf8)
            }
            lens.isHidden=true;previewRoom();state.text="Гостиная";hint.text=nil;crosshair.isHidden=true
            menu.isHidden = mode != "menu" && mode != "graphics"
            if mode=="survey" {startSurvey();return}
            if mode=="pause" {menu.show(true)}
            if mode=="graphics" {menu.show(false,settings:true)}
            editor.isHidden = !["room","numbers","cache","fine","corners","collect"].contains(mode)
            if !editor.isHidden {
                panel.isHidden=false;tool=["room","corners"].contains(mode) ? 1 : (["numbers","collect"].contains(mode) ? 2 : 0);editor.configuration?.title="Игрок";changeSection()
            }
            if mode=="corners" {
                floorHeight=0;draft=[SIMD3(0,0,0),SIMD3(1,0,0),SIMD3(1,0,1)]
                state.text="ГРАНИЦА  /  3 УГЛ.";hint.text="Добавьте остальные углы или нажмите «Замкнуть».";syncDock()
            }
            if mode=="fine" {toggleFine()}
            if mode=="player" {hud.isHidden=false;gearTop.constant=59;hud.update(500,9800,1,4,1.4);DispatchQueue.main.asyncAfter(deadline:.now()+0.4){
                let rect=CGRect(x:self.camera.bounds.midX-30,y:self.camera.bounds.midY-40,width:60,height:80)
                self.outline.path=self.targetCorners(rect).cgPath;self.film.path=self.highlights.cgPath
            }}
            if mode=="numbers" { DispatchQueue.main.asyncAfter(deadline:.now()+0.5){
                self.numbers("Размеры коробки",message:"",fields:[("Ширина",35),("Высота",22),("Глубина",25)]){_ in}
            }}
            return
        }
        #endif
        button(alignButton,"Отметить позицию",#selector(recordAlignment))
        alignButton.translatesAutoresizingMaskIntoConstraints=false;view.addSubview(alignButton)
        NSLayoutConstraint.activate([alignButton.bottomAnchor.constraint(equalTo:view.safeAreaLayoutGuide.bottomAnchor,constant:-10),alignButton.centerXAnchor.constraint(equalTo:view.centerXAnchor)])
        alignButton.isHidden=true
        view.bringSubviewToFront(menu)
        loadSession()
        let link = CADisplayLink(target: self, selector: #selector(refresh))
        link.preferredFramesPerSecond = 60
        link.add(to: .main, forMode: .common)
        clock = link
    }

    private func buildControls() {
        crosshair.text = "·"
        crosshair.font = .monospacedSystemFont(ofSize: 24, weight: .medium)
        for label in [crosshair, state, hint, sliderLabel] {
            label.textColor = .white
        }
        state.font=huntFont(23,.bold); state.textColor = UIColor(red:0.51,green:1,blue:0.38,alpha:1)
        hint.font=huntFont(17);hint.numberOfLines=2
        sliderLabel.font=huntFont(16)
        state.adjustsFontSizeToFitWidth=true;state.minimumScaleFactor=0.65
        let labels = stack([state,hint],axis:.vertical)
        for label in [state,hint,crosshair] {glow(label,.black,3);label.shadowColor = .black;label.shadowOffset=CGSize(width:1,height:1)}
        hud.frame=view.bounds;hud.autoresizingMask=[.flexibleWidth,.flexibleHeight];view.addSubview(hud);hud.isHidden=true
        gear.setImage(UIImage(systemName:"gearshape.fill",withConfiguration:UIImage.SymbolConfiguration(pointSize:23)),for:.normal)
        gear.tintColor=UIColor(red:0.77,green:0.85,blue:1,alpha:1)
        gear.accessibilityLabel="Меню";glow(gear,.black,3)
        gear.addTarget(self,action:#selector(pauseHunt),for:.touchUpInside)
        button(editor, "Редактор", #selector(toggleEditor))
        button(place, "Поставить", #selector(placeCache))
        button(choose, "Список", #selector(chooseCache))
        button(assign, "Комната", #selector(assignRoom))
        button(floorButton, "Задать пол", #selector(setFloor))
        button(corner, "Угол", #selector(roomStep))
        button(roomList, "Список", #selector(chooseRoom))
        button(finishRoom, "Замкнуть", #selector(addRoom))
        button(undo, "Убрать угол", #selector(removeCorner))
        button(save, "Сохранить", #selector(saveLevel))
        

        tool = 0
        setting.selectedSegmentIndex = 0
        setting.addTarget(self, action: #selector(updateSlider), for: .valueChanged)
        slider.addTarget(self, action: #selector(changeAdjustment), for: .valueChanged)
        slider.accessibilityLabel = "Значение параметра"
        button(smaller,"−",#selector(stepValue(_:)))
        button(larger,"+",#selector(stepValue(_:)))
        smaller.accessibilityLabel="Минус сантиметр"; larger.accessibilityLabel="Плюс сантиметр"
        for key in [smaller,larger] {
            key.widthAnchor.constraint(equalToConstant:44).isActive=true
            key.heightAnchor.constraint(equalToConstant:44).isActive=true
        }
        button(adjustButton,"Настроить",#selector(toggleFine))
        button(modeButton,"Уровень",#selector(levelOptions))
        button(newCache,"Новый",#selector(startNewCache))
        button(parameter,"Параметр",#selector(pickParameter))
        adjustments.axis = .horizontal;adjustments.spacing=5
        for v in [parameter as UIView,smaller,slider,larger] {adjustments.addArrangedSubview(v)}
        parameter.widthAnchor.constraint(equalToConstant:127).isActive=true
        adjustments.isHidden=true
        configure(cacheControls,with:[choose,place,newCache,adjustButton])
        configure(roomControls,with:[roomList,corner,floorButton])
        roomActions.axis = .horizontal;roomActions.spacing=12;roomActions.distribution = .fillEqually
        roomActions.addArrangedSubview(undo);roomActions.addArrangedSubview(finishRoom)
        roomActions.isHidden=true
        camera.addGestureRecognizer(UITapGestureRecognizer(target:self,action:#selector(pickInView(_:))))
        slider.widthAnchor.constraint(greaterThanOrEqualToConstant:68).isActive=true
        slider.minimumTrackTintColor=amber
        button(giftMenu, "Подарки и цены", #selector(giftOptions))
        button(cartMenu, "Тележка", #selector(cartOptions))
        configure(huntControls,with:[giftMenu,cartMenu])
        configure(panel,with:[cacheControls,roomControls,huntControls])
        panel.isHidden=true
        toolsDock.axis = .vertical;toolsDock.spacing=6
        for i in [1,0,2] {
            let b=UIButton(type:.custom)
            button(b,toolNames[i],#selector(switchTool(_:)))
            b.tag=100+i; modes.append(b);toolsDock.addArrangedSubview(b)
        }
        toolsDock.addArrangedSubview(modeButton)
        let symbols=["square.dashed","cube","shippingbox"]
        func key(_ b:UIButton,_ symbol:String,_ main:Bool=false){
            var c=b.configuration ?? .plain()
            c.contentInsets = .init(top:2,leading:4,bottom:2,trailing:4)
            c.background.cornerRadius=main ? 28 : 21
            c.background.backgroundColor=main ? UIColor(red:0.36,green:0.25,blue:0.01,alpha:0.84) : UIColor(red:0.015,green:0.045,blue:0.12,alpha:0.78)
            c.background.strokeWidth=main ? 2 : 1.5
            c.background.strokeColor=main ? hud.gold.withAlphaComponent(0.8) : hud.blue.withAlphaComponent(0.42)
            c.baseForegroundColor=main ? hud.gold : UIColor(red:0.81,green:0.89,blue:1,alpha:1)
            c.image=UIImage(systemName:symbol,withConfiguration:UIImage.SymbolConfiguration(pointSize:main ? 19 : 14,weight:.bold))
            c.imagePadding=5;c.imagePlacement=main ? .top : .leading
            c.titleTextAttributesTransformer=UIConfigurationTextAttributesTransformer{v in var v=v;v.font=huntFont(16,.bold);return v}
            b.configuration=c
            let h=b.heightAnchor.constraint(equalToConstant:main ? 62 : 44);h.priority = .defaultHigh;h.isActive=true
            b.titleLabel?.adjustsFontSizeToFitWidth=true
            b.titleLabel?.minimumScaleFactor=0.72
        }
        for (i,b) in modes.enumerated(){key(b,symbols[i])}
        key(modeButton,"externaldrive");key(save,"square.and.arrow.down");key(editor,"play.fill")
        key(choose,"list.bullet");key(newCache,"plus");key(adjustButton,"slider.horizontal.3")
        key(place,"scope",true);key(roomList,"list.bullet");key(corner,"plus.viewfinder",true)
        key(floorButton,"arrow.down.to.line");key(undo,"arrow.uturn.backward")
        key(finishRoom,"checkmark");key(giftMenu,"gift");key(cartMenu,"cart")
        key(parameter,"chevron.down");key(smaller,"minus");key(larger,"plus");smaller.configuration?.title=nil;larger.configuration?.title=nil
        cacheControls.spacing=6;roomControls.spacing=6;huntControls.spacing=8
        for item in [crosshair as UIView,labels,editor,panel,toolsDock,gear,save,adjustments,roomActions] {
            item.translatesAutoresizingMaskIntoConstraints=false;view.addSubview(item)
        }
        let safe=view.safeAreaLayoutGuide
        gearTop=gear.topAnchor.constraint(equalTo:labels.topAnchor)
        NSLayoutConstraint.activate([
            crosshair.centerXAnchor.constraint(equalTo:camera.centerXAnchor),crosshair.centerYAnchor.constraint(equalTo:camera.centerYAnchor),
            labels.leadingAnchor.constraint(equalTo:safe.leadingAnchor,constant:12),labels.topAnchor.constraint(equalTo:safe.topAnchor,constant:10),
            labels.widthAnchor.constraint(lessThanOrEqualTo:safe.widthAnchor,multiplier:0.6),
            gear.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-6),gearTop,
            gear.widthAnchor.constraint(equalToConstant:46),gear.heightAnchor.constraint(equalToConstant:46),
            editor.trailingAnchor.constraint(equalTo:gear.leadingAnchor,constant:-4),editor.topAnchor.constraint(equalTo:labels.topAnchor),
            save.trailingAnchor.constraint(equalTo:editor.leadingAnchor,constant:-8),save.topAnchor.constraint(equalTo:labels.topAnchor),
            save.widthAnchor.constraint(equalToConstant:106),editor.widthAnchor.constraint(equalToConstant:87),
            labels.trailingAnchor.constraint(lessThanOrEqualTo:save.leadingAnchor,constant:-6),
            toolsDock.leadingAnchor.constraint(equalTo:labels.leadingAnchor),toolsDock.centerYAnchor.constraint(equalTo:safe.centerYAnchor,constant:17),
            toolsDock.widthAnchor.constraint(equalToConstant:101),
            panel.trailingAnchor.constraint(equalTo:safe.trailingAnchor,constant:-10),
            panel.topAnchor.constraint(equalTo:toolsDock.centerYAnchor,constant:-99),
            panel.widthAnchor.constraint(equalToConstant:111),
            adjustments.leadingAnchor.constraint(equalTo:toolsDock.trailingAnchor,constant:12),
            adjustments.trailingAnchor.constraint(equalTo:panel.leadingAnchor,constant:-12),
            adjustments.bottomAnchor.constraint(equalTo:safe.bottomAnchor,constant:-7),
            roomActions.centerXAnchor.constraint(equalTo:safe.centerXAnchor),
            roomActions.widthAnchor.constraint(equalToConstant:252),
            roomActions.bottomAnchor.constraint(equalTo:adjustments.bottomAnchor)
        ])
        changeSection()
    }

    private func button(_ button: UIButton, _ title: String, _ action: Selector) {
        var config = UIButton.Configuration.plain()
        config.buttonSize = .medium
        config.cornerStyle = .fixed
        config.background.cornerRadius = 0
        config.background.strokeWidth = 1
        config.background.strokeColor = lineBlue
        config.contentInsets = .init(top:11,leading:5,bottom:11,trailing:5)
        config.titleLineBreakMode = .byTruncatingTail
        config.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { incoming in
            var out = incoming; out.font = huntFont(17,.semibold); return out
        }
        config.title = title
        let primary = button === place || button === finishRoom || button === shoot || button === corner
        config.background.backgroundColor = primary ? amber : consoleInk
        config.background.strokeWidth = primary ? 0 : 1
        config.baseForegroundColor = primary ? consoleInk : .white
        button.configuration = config
        button.addTarget(self, action: action, for: .touchUpInside)
    }

    private func stack(_ views: [UIView], axis: NSLayoutConstraint.Axis = .horizontal) -> UIStackView {
        let stack = UIStackView(arrangedSubviews: views)
        stack.axis = axis
        stack.spacing = 4
        if axis == .horizontal { stack.distribution = .fillProportionally }
        return stack
    }

    private func configure(_ stack: UIStackView, with views: [UIView]) {
        stack.axis = .vertical
        stack.spacing = 4
        for view in views { stack.addArrangedSubview(view) }
    }


    private func loadSession() {
        guard ARWorldTrackingConfiguration.isSupported else {
            failed = true
            state.text = "Пространственный трекинг недоступен."
            return
        }
        let config = ARWorldTrackingConfiguration()
        CameraRate.select(config)
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal]
        do {
            if FileManager.default.fileExists(atPath: levelFile.path) {
                let (level,map) = try openLevel()
                baseMap = level.worldMap
                baseAnchors = Set(level.caches.map(\.anchorID))
                hunt = level.hunt ?? HuntSetup()
                rooms = level.rooms
                selectedRoomID = rooms.first?.id
                drawingRoom = rooms.isEmpty
                caches = level.caches.map { cache in
                    var adjusted = cache
                    adjusted.size = SIMD3(Adjustment.width.clamp(cache.size.x),
                                          Adjustment.height.clamp(cache.size.y),
                                          Adjustment.depth.clamp(cache.size.z))
                    return adjusted
                }
                restoreSetup()
                config.initialWorldMap = map
            } else if FileManager.default.fileExists(atPath: oldMapFile.path) {
                let map = try decodeMap(Data(contentsOf: oldMapFile))
                if let anchor = map.anchors.first(where: { $0.name == "christmas-cache" }) {
                    caches = [Cache(id: UUID(), name: "Тайник 1", anchorID: anchor.identifier,
                                    roomID: nil, size: boxSize)]
                }
                config.initialWorldMap = map
            }
        } catch {
            failed = true
            state.text = "Не удалось открыть сохранённый уровень"
            hint.text = error.localizedDescription
            return
        }
        restoring = config.initialWorldMap != nil
        hint.text = restoring ? "Вернитесь к месту сохранения и осмотрите комнату."
            : "Откройте редактор, чтобы отметить комнаты и поставить тайники."
        rebuildReferences()
        config.detectionImages = referenceImages
        config.maximumNumberOfTrackedImages = 4
        collector.restore()
        camera.session.run(config, options: [.resetTracking, .removeExistingAnchors])
        updateSaveTitle()
    }

    private func decodeMap(_ data: Data) throws -> ARWorldMap {
        guard let map = try NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return map
    }

    private func trackedFrame() -> ARFrame? {
        guard !failed, let frame = camera.session.currentFrame,
              case .normal = frame.camera.trackingState else { return nil }
        return frame
    }

    private func room(at position: SIMD4<Float>) -> UUID? {
        let point = FloorPoint(SIMD3(position.x, position.y, position.z))
        let matches = rooms.filter { $0.contains(point) }
        return matches.first(where: { $0.id == activeRoom })?.id ?? matches.first?.id
    }

    @objc private func toggleEditor() {
        if alignment != nil { alignment=nil;alignButton.isHidden=true;failed=false;dirty=false;loadSession();editor.configuration?.title="Редактор";return }
        if capture != nil { endCapture(); return }
        collector.clearTransient()
        if !editorVisible || tool != 2 {figureFinder.resetTracks()}
        if !editorVisible && !startedEditing {
            startedEditing=true
            if rooms.isEmpty {tool=1}
        }
        panel.isHidden.toggle()
        editor.configuration?.title = editorVisible ? "Игрок" : "Редактор"
        changeSection()
    }

    @objc private func switchTool(_ sender:UIButton){
        guard tool != sender.tag-100 else{return}
        tool=sender.tag-100;changeSection()
    }
    @objc private func startNewCache(){
        selectCache(nil);hint.text="Наведите прицел на подарок и нажмите «Поставить»."
    }
    @objc private func pickParameter(){
        let menu=sheet("Что изменить?",source:parameter)
        for option in Adjustment.allCases where placing || !option.changesPosition {
            let cm=Int((settingValue(option)*100).rounded())
            menu.addAction(ConsoleAction(title:"\(option.label)    \(cm) см",style:.default){_ in
                self.setting.selectedSegmentIndex=option.rawValue;self.updateSlider()
            })
        }
        present(menu,animated:false)
    }
    @objc private func roomStep(){
        if drawingRoom && floorHeight==nil {setFloor()} else {addCorner()}
        syncDock()
    }
    private func syncDock(){
        let hidden = !editorVisible || capture != nil || alignment != nil
        toolsDock.isHidden=hidden;save.isHidden=hidden
        roomActions.isHidden=hidden || tool != 1 || !drawingRoom || draft.isEmpty
        if hidden || tool != 0 {adjustments.isHidden=true}
        floorButton.isHidden = !drawingRoom || !draft.isEmpty || floorHeight==nil
        floorButton.configuration?.title="Сменить пол"
        corner.configuration?.title = !drawingRoom ? "Новая комната" : (floorHeight==nil ? "Задать пол" : "+ Угол")
        place.configuration?.title=placing ? "Поставить" : "Переместить"
        newCache.isEnabled=selectedID != nil
        finishRoom.isEnabled=draft.count>=3 && !busy && !restoring
        undo.isEnabled = !draft.isEmpty && !busy
    }
    @objc private func toggleFine(){
        adjustments.isHidden.toggle()
        adjustButton.configuration?.title=adjustments.isHidden ? "Настроить" : "Готово"
        updateSlider()
    }
    @objc private func changeSection() {
        adjustments.isHidden=true
        adjustButton.configuration?.title="Настроить"
        for b in modes {
            let active=b.tag==100+tool
            var c=b.configuration
            c?.background.strokeColor=active ? hud.gold : hud.blue.withAlphaComponent(0.42)
            c?.baseForegroundColor=active ? hud.gold : hud.blue
            b.configuration=c
        }
        syncDock()
        lastUIUpdate=0
        let roomSection = tool == 1
        cacheControls.isHidden = tool != 0
        huntControls.isHidden = tool != 2
        roomControls.isHidden = !roomSection
        if editingRooms {
            hint.text = !drawingRoom ? "Контур готов. Сохраните уровень." : floorHeight == nil
                ? "Шаг 1   /   Наведитесь на пол и нажмите «Задать пол»."
                : "Отметьте точки вдоль границы комнаты по порядку, затем нажмите «Замкнуть»."
        } else if editorVisible && tool == 2 {
            hint.text = "Выберите подарок или настройте коробку-тележку."
        } else if editorVisible {
            hint.text = "Наведитесь и нажмите «Поставить» или коснитесь рамки."
        } else {
            hint.text = rooms.isEmpty ? "Настройте комнаты и тайники в редакторе." : nil
        }
        updateSlider()
    }

    private func settingValue(_ setting: Adjustment) -> Float {
        switch setting {
        case .distance: return distance
        case .horizontal: return horizontal
        case .vertical: return vertical
        case .width: return boxSize.x
        case .height: return boxSize.y
        case .depth: return boxSize.z
        }
    }

    @objc private func updateSlider() {
        slider.minimumValue = adjustment.range.lowerBound
        slider.maximumValue = adjustment.range.upperBound
        slider.value = settingValue(adjustment)
        let centimeters = Int((slider.value * 100).rounded())
        parameter.configuration?.title = "\(adjustment.label)  \(centimeters) см"
        slider.accessibilityValue = "\(centimeters) см"
        slider.isEnabled = !busy && (placing || !adjustment.changesPosition)
    }

    @objc private func stepValue(_ sender:UIButton) {
        guard slider.isEnabled else{return}
        slider.value += sender === larger ? 0.01 : -0.01
        changeAdjustment()
        UISelectionFeedbackGenerator().selectionChanged()
    }

    @objc private func pickInView(_ tap:UITapGestureRecognizer) {
        guard editorVisible,tool==0,!restoring,!busy,
              menu.isHidden,let frame=trackedFrame() else{return}
        let p=tap.location(in:camera)
        var nearest:CGFloat = .greatestFiniteMagnitude
        var choice:Cache?
        for c in caches {
            guard let anchor=frame.anchors.first(where:{$0.identifier==c.anchorID}),
                  let rect=rectangle(anchor.transform,dimensions:c.size,frame:frame),
                  rect.insetBy(dx:min(0,(rect.width-44)/2),dy:min(0,(rect.height-44)/2)).contains(p) else{continue}
            let score=hypot(rect.midX-p.x,rect.midY-p.y)
            if score<nearest {nearest=score;choice=c}
        }
        if let choice {
            selectCache(choice)
            UISelectionFeedbackGenerator().selectionChanged()
            hint.text="Выбран \(choice.name). Размер меняется сразу."
        }
    }

    @objc private func changeAdjustment() {
        guard editorVisible, !busy else { return }
        let value = (slider.value * 100).rounded() / 100
        switch adjustment {
        case .distance: distance = value
        case .horizontal: horizontal = value
        case .vertical: vertical = value
        case .width: boxSize.x = value
        case .height: boxSize.y = value
        case .depth: boxSize.z = value
        }
        if !adjustment.changesPosition, let index = selectedIndex {
            caches[index].size = boxSize
            markChanged()
        }
        updateSlider()
    }

    private func placementTransform(_ frame: ARFrame) -> simd_float4x4 {
        let transform = frame.camera.transform
        let up = SIMD3<Float>(0, 1, 0)
        let direction = -SIMD3(transform.columns.2.x, transform.columns.2.y, transform.columns.2.z)
        let across = simd_cross(direction, up)
        let right = simd_length_squared(across) > 0.0001 ? simd_normalize(across) : SIMD3<Float>(1, 0, 0)
        let origin = SIMD3(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
        let point = origin + direction * distance + right * horizontal + up * vertical
        var result = matrix_identity_float4x4
        result.columns.0 = SIMD4(right, 0)
        result.columns.2 = SIMD4(simd_cross(right, up), 0)
        result.columns.3 = SIMD4(point, 1)
        return result
    }

    @objc private func placeCache() {
        guard editorVisible, !restoring, !busy, let frame = trackedFrame() else { return }
        if !placing {
            placing = true
            setting.selectedSegmentIndex = Adjustment.distance.rawValue
            hint.text = "Наведите крест на новую позицию. Нажмите «Поставить»."
            updateSlider()
            return
        }
        let index = selectedIndex
        let id = selectedID ?? UUID()
        let transform = placementTransform(frame)
        let anchor = ARAnchor(name: "christmas-cache-\(id.uuidString)", transform: transform)
        if let index = index {
            let previous = caches[index].anchorID
            if let old = frame.anchors.first(where: { $0.identifier == previous }) {
                camera.session.remove(anchor: old)
            }
            caches[index].anchorID = anchor.identifier
            caches[index].roomID = room(at: transform.columns.3)
            caches[index].size = boxSize
        } else {
            let count = caches.count + 1
            let name = nextName("Тайник", startingAt: count, existing: caches.map(\.name))
            caches.append(Cache(id: id, name: name, anchorID: anchor.identifier,
                                roomID: room(at: transform.columns.3), size: boxSize))
        }
        camera.session.add(anchor: anchor)
        selectedID = id
        placing = false
        setting.selectedSegmentIndex = Adjustment.width.rawValue
        hint.text = "Готово. «Новый» добавит ещё один тайник. Цена и фото в списке."
        markChanged()
        updateSlider()
    }

    @objc private func chooseCache() {
        let menu = sheet("Тайники", source: choose)
        menu.addAction(ConsoleAction(title: "Новый тайник", style: .default) { [weak self] _ in
            self?.selectCache(nil)
        })
        for cache in caches {
            menu.addAction(ConsoleAction(title: cache.name, style: .default) { [weak self] _ in
                self?.selectCache(cache)
            })
        }
        if let index=selectedIndex {
            let item=caches[index]
            menu.addAction(ConsoleAction(title:"Цена и фото · "+item.name,style:.default){_ in self.configureGift(item)})
            if !rooms.isEmpty {menu.addAction(ConsoleAction(title:"Назначить комнату · "+item.name,style:.default){_ in self.assignRoom()})}
            menu.addAction(ConsoleAction(title: "Удалить выбранный", style: .destructive) { [weak self] _ in
                self?.removeSelectedCache()
            })
        }
        present(menu, animated: true)
    }

    private func selectCache(_ cache: Cache?) {
        hint.text=cache == nil ? "Наведитесь на подарок и нажмите «Поставить»." : "«Настроить» меняет размеры. Цена и фото в списке."
        selectedID = cache?.id
        placing = cache == nil
        boxSize = cache?.size ?? Self.defaultSize
        distance = 0.8
        horizontal = 0
        vertical = 0
        setting.selectedSegmentIndex = placing ? Adjustment.distance.rawValue : Adjustment.width.rawValue
        updateSlider()
    }

    private func removeSelectedCache() {
        guard !busy, let index = selectedIndex else { return }
        let selected = caches.remove(at: index)
        hunt.photos.removeAll { $0.owner == selected.id.uuidString }
        applyReferences()
        if let anchor = camera.session.currentFrame?.anchors.first(where: { $0.identifier == selected.anchorID }) {
            camera.session.remove(anchor: anchor)
        }
        selectCache(nil)
        markChanged()
    }

    @objc private func assignRoom() {
        guard selectedIndex != nil else { return }
        let menu = sheet("Комната тайника", source: assign)
        for room in rooms {
            menu.addAction(ConsoleAction(title: room.name, style: .default) { [weak self] _ in
                guard let self = self, let index = self.selectedIndex else { return }
                self.caches[index].roomID = room.id
                self.markChanged()
            })
        }
        present(menu, animated: true)
    }

    private func sheet(_ title: String, source: UIButton) -> ConsoleDialog {
        let menu = ConsoleDialog(title: title, message: nil, preferredStyle: .actionSheet)
        menu.addAction(ConsoleAction(title: "Отмена", style: .cancel))
        return menu
    }

    private func floorRay() -> ARRaycastQuery? {
        let center = CGPoint(x: camera.bounds.midX, y: camera.bounds.midY)
        return camera.raycastQuery(from: center, allowing: .estimatedPlane, alignment: .horizontal)
    }

    @objc private func setFloor() {
        guard editingRooms, !restoring, !busy, draft.isEmpty, trackedFrame() != nil else { return }
        guard let query = floorRay(), query.direction.y < -0.1,
              let hit = camera.session.raycast(query).first else {
            hint.text = "Наведите крест на открытый участок пола и немного осмотритесь."
            return
        }
        floorHeight = hit.worldTransform.columns.3.y
        hint.text = "Шаг 2   /   Наведитесь на первый угол и нажмите «+ Угол»."
    }

    @objc private func addCorner() {
        if editingRooms && !drawingRoom && !busy && !restoring {
            selectedRoomID=nil;drawingRoom=true
            hint.text=floorHeight == nil ? "Наведите на пол и нажмите «Задать пол»." : "Новая комната. Отметьте углы по порядку."
            return
        }
        guard editingRooms, !restoring, !busy, trackedFrame() != nil, let floorHeight = floorHeight else { return }
        guard let query = floorRay(), query.direction.y < -0.05, query.origin.y > floorHeight else {
            hint.text = "Наклоните камеру вниз, к точке на уровне пола."
            return
        }
        let distance = (floorHeight - query.origin.y) / query.direction.y
        let point = query.origin + query.direction * distance
        if draft.count >= 3, let first = draft.first, simd_distance(first, point) <= 0.12 {
            addRoom()
            return
        }
        guard draft.allSatisfy({ simd_distance(SIMD2($0.x, $0.z), SIMD2(point.x, point.z)) > 0.12 }) else {
            hint.text = "Эта точка уже отмечена. Наведитесь на следующую."
            return
        }
        draft.append(point)
        hint.text = draft.count < 3 ? "Отметьте следующий угол по порядку." : "Добавьте остальные углы или нажмите «Замкнуть»."
    }

    @objc private func removeCorner() {
        guard !draft.isEmpty else { return }
        draft.removeLast()
        hint.text = "Отмечено точек · \(draft.count)"
    }

    @objc private func addRoom() {
        guard draft.count >= 3, !busy, let frame = trackedFrame() else { return }
        let points = draft.map(FloorPoint.init)
        guard let last = points.last else { return }
        var area: Float = 0
        var previous = last
        for point in points {
            area += previous.x * point.z - point.x * previous.z
            previous = point
        }
        guard abs(area) > 0.2 else {
            hint.text = "Нужны точки, отмеченные по периметру комнаты."
            return
        }
        let name = selectedRoom?.name ?? nextName("Комната", startingAt: rooms.count + 1, existing: rooms.map(\.name))
        let room = Room(id: selectedRoomID ?? UUID(), name: name, floorY: floorHeight, polygon: points, passages: selectedRoom?.passages)
        if let index = rooms.firstIndex(where: { $0.id == room.id }) {
            rooms[index] = room
        } else {
            rooms.append(room)
        }
        selectedRoomID = room.id
        drawingRoom = false
        for index in caches.indices where caches[index].roomID == nil {
            if let anchor = frame.anchors.first(where: { $0.identifier == caches[index].anchorID }) {
                caches[index].roomID = self.room(at: anchor.transform.columns.3)
            }
        }
        draft.removeAll()
        hint.text = "\(name) · контур замкнут. Сохраните уровень."
        markChanged()
    }

    @objc private func chooseRoom() {
        let menu = sheet("Комнаты", source: roomList)
        func select(_ room: Room?) {
            func apply() {
                self.draft.removeAll()
                self.selectedRoomID = room?.id
                self.drawingRoom = room == nil
                self.hint.text = room == nil ? "Отметьте углы по порядку и нажмите «Замкнуть»." : "Комната выбрана. Изменить границу можно в списке комнат."
            }
            guard !self.draft.isEmpty else { apply(); return }
            let alert = ConsoleDialog(title: "Отбросить незавершённый контур?", message: nil, preferredStyle: .alert)
            alert.addAction(ConsoleAction(title: "Продолжить разметку", style: .cancel))
            alert.addAction(ConsoleAction(title: "Отбросить", style: .destructive) { _ in apply() })
            self.present(alert, animated: true)
        }
        for room in rooms {
            menu.addAction(ConsoleAction(title: room.name, style: .default) { _ in select(room) })
        }
        menu.addAction(ConsoleAction(title: "Новая комната", style: .default) { _ in select(nil) })
        if let room = selectedRoom, !drawingRoom {
            menu.addAction(ConsoleAction(title: "Изменить контур", style: .default) { _ in
                guard let y = room.floorY ?? self.floorHeight else {
                    self.hint.text = "Задайте пол, затем выберите «Изменить контур»."
                    return
                }
                self.floorHeight = y
                self.draft = room.polygon.map { SIMD3($0.x, y, $0.z) }
                self.drawingRoom = true
                self.hint.text = "Уберите последние углы и поставьте новые. Нажмите «Замкнуть»."
            })
            menu.addAction(ConsoleAction(title: "Удалить " + room.name, style: .destructive) { _ in
                let alert = ConsoleDialog(title: "Удалить " + room.name + "?", message: "Тайники останутся на своих местах.", preferredStyle: .alert)
                alert.addAction(ConsoleAction(title: "Отмена", style: .cancel))
                alert.addAction(ConsoleAction(title: "Удалить", style: .destructive) { _ in
                    self.rooms.removeAll { $0.id == room.id }
                    let anchors = self.camera.session.currentFrame?.anchors ?? []
                    for i in self.caches.indices where self.caches[i].roomID == room.id {
                        let anchor = anchors.first { $0.identifier == self.caches[i].anchorID }
                        self.caches[i].roomID = anchor.flatMap { self.room(at: $0.transform.columns.3) }
                    }
                    select(self.rooms.first)
                    self.markChanged()
                })
                self.present(alert, animated: true)
            })
        }
        present(menu, animated: true)
    }

    private func nextName(_ label: String, startingAt number: Int, existing: [String]) -> String {
        var suffix = number
        while existing.contains("\(label) \(suffix)") { suffix += 1 }
        return "\(label) \(suffix)"
    }

    private func markChanged() {
        dirty = true
        updateSaveTitle()
    }

    private func updateSaveTitle() {
        save.configuration?.title = dirty ? "Сохранить •" : "Сохранить"
    }

    private func mappingReady(_ frame: ARFrame) -> Bool {
        frame.worldMappingStatus == .mapped || frame.worldMappingStatus == .extending
    }

    @objc private func saveLevel() {
        guard !failed, !busy, !restoring else { return }
        guard draft.isEmpty else {
            hint.text = "Завершите или уберите черновик комнаты перед сохранением."
            return
        }
        let savedHunt = hunt
        let savedRooms = rooms
        let savedCaches = caches
        let ids = Set(savedCaches.map(\.anchorID))
        if let stable=baseMap, ids == baseAnchors {
            do {
                try writeLevel(SavedLevel(hunt:savedHunt,worldMap:stable,rooms:savedRooms,caches:savedCaches))
                dirty=false;updateSaveTitle();hint.text="Уровень сохранён."
            } catch { hint.text=error.localizedDescription }
            return
        }
        guard let frame=trackedFrame(),mappingReady(frame) else {hint.text="Осмотрите комнату, чтобы сохранить новые точки.";return}
        busy = true
        camera.session.getCurrentWorldMap { [weak self] map, error in
            DispatchQueue.main.async {
                guard let self = self else { return }
                defer { self.busy = false }
                guard let map = map, ids.isSubset(of: Set(map.anchors.map(\.identifier))) else {
                    self.hint.text = error?.localizedDescription ?? "Карта ещё строится. Осмотрите комнату и повторите."
                    return
                }
                do {
                    map.anchors.removeAll { anchor in
                        anchor is ARImageAnchor || (anchor.name?.hasPrefix("christmas-cache") == true && !ids.contains(anchor.identifier))
                    }
                    let data = try NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true)
                    let level = SavedLevel(hunt: savedHunt, worldMap: data, rooms: savedRooms, caches: savedCaches)
                    try self.writeLevel(level)
                    self.baseMap=data; self.baseAnchors=ids
                    self.dirty = false
                    self.updateSaveTitle()
                    self.hint.text = "Уровень сохранён."
                } catch {
                    self.hint.text = "Сохранение: " + error.localizedDescription
                }
            }
        }
    }

    @objc private func confirmReset() {
        guard !busy else { return }
        let alert = ConsoleDialog(title: "Очистить уровень?",
            message: "Тайники, комнаты и сохранённая привязка будут удалены.", preferredStyle: .alert)
        alert.addAction(ConsoleAction(title: "Отмена", style: .cancel))
        alert.addAction(ConsoleAction(title: "Очистить", style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            do {
                for file in [self.oldMapFile, self.levelFile,self.previousFile,self.setupFile] where FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.removeItem(at: file)
                }
                self.baseMap=nil;self.baseAnchors=[];self.usingBackup=false
                self.selectedRoomID = nil
                self.drawingRoom = true
                self.hunt = HuntSetup()
                self.collector.reset()
                self.rooms.removeAll()
                self.caches.removeAll()
                self.draft.removeAll()
                self.floorHeight = nil
                self.activeRoom = nil
                self.candidateRoom = nil
                self.failed = false
                self.dirty = false
                self.selectCache(nil)
                self.loadSession()
            } catch {
                self.hint.text = error.localizedDescription
            }
        })
        present(alert, animated: true)
    }

    @objc private func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard UIApplication.shared.applicationState == .active else{lens.stop();survey?.stop();return}
        if let survey {survey.sample(camera.session.currentFrame);return}
        guard menu.isHidden else{lens.stop();meter.isHidden=true;return}
        let clean = capture != nil || alignment != nil
        save.isHidden = clean || !editorVisible
        if clean || !editorVisible {roomActions.isHidden=true;adjustments.isHidden=true}
        gear.isHidden=clean
        hud.isHidden=clean || editorVisible
        if hud.isHidden {hud.board.isHidden=true}
        gearTop.constant=hud.isHidden ? 0 : 59
        editor.isHidden = !editorVisible && !clean
        let heat=ProcessInfo.processInfo.thermalState
        let wantsEffects = !nativeCamera && !clean && !editorVisible && !lens.bypassed
            && heat != .serious && heat != .critical && !failed && !restoring
            && presentedViewController == nil && style.contains(where:{$0>0})
        if wantsEffects,let frame=camera.session.currentFrame,
           let orientation=view.window?.windowScene?.interfaceOrientation,orientation.isLandscape {
            lens.strength = style[0]*0.002
            lens.effects = SIMD3(style[1],style[2],style[3])/100
            lens.render(frame,orientation:orientation)
        } else {lens.stop()}
        meter.update(camera.session.currentFrame,metal:wantsEffects && !lens.isHidden,enabled:menu.meter && !editorVisible)
        toolsDock.isHidden = !editorVisible
        for badge in badges.values { badge.isHidden = true }
        film.path=nil;highlights=UIBezierPath()
        outline.path = nil
        preview.path = nil
        let frame = trackedFrame()
        let ready = frame != nil && !restoring && !busy
        if let a=alignment {
            toolsDock.isHidden=true;alignButton.isEnabled=ready;alignButton.isHidden=false
            state.text="Совмещение разметки"
            let index=a.firstWorld == nil ? 0 : 1
            hint.text="Поместите камеру в прежний центр «"+a.names[index]+"». Объектив направьте в комнату."
            crosshair.isHidden=true
            return
        }
        crosshair.isHidden = !editorVisible || !ready || (editorVisible && !placing && !editingRooms)
        editor.isEnabled = !busy
        panel.isUserInteractionEnabled = !busy
        toolsDock.isUserInteractionEnabled = !busy
        let uiNow=CACurrentMediaTime()
        if editorVisible && (uiNow-lastUIUpdate>0.10 || !ready) {
            lastUIUpdate=uiNow
            choose.isEnabled = ready
            place.isEnabled = ready
            assign.isEnabled = ready && selectedIndex != nil && !rooms.isEmpty
            floorButton.isEnabled = ready && drawingRoom && draft.isEmpty
            roomList.isEnabled = ready
            syncDock()
            corner.isEnabled=ready
            finishRoom.isEnabled=ready && draft.count>=3
            undo.isEnabled=ready && !draft.isEmpty
            save.isEnabled = ready && ((baseMap != nil && Set(caches.map(\.anchorID)) == baseAnchors) || frame.map(mappingReady) == true)
            slider.isEnabled = ready && (placing || !adjustment.changesPosition)
            smaller.isEnabled = slider.isEnabled && slider.value > slider.minimumValue
            larger.isEnabled = slider.isEnabled && slider.value < slider.maximumValue
            let cache = selectedIndex.map { caches[$0] }
            let assigned = rooms.first { $0.id == cache?.roomID }?.name ?? "Без комнаты"
            assign.configuration?.title = cache == nil ? "Комната" : assigned
            choose.configuration?.title = "Список"
            place.configuration?.title = placing ? "Поставить" : "Переместить"
        }

        guard !failed else { return }
        guard let frame = frame else {
            activeRoom = nil
            candidateRoom = nil
            state.text = restoring ? "Восстанавливаю привязку…" : "Определяю положение телефона…"
            return
        }
        if restoring {
            let cacheIDs = Set(caches.map(\.anchorID))
            guard cacheIDs.isSubset(of: Set(frame.anchors.map(\.identifier))) else {
                state.text = "Восстанавливаю привязку…"
                return
            }
            restoring = false
            hint.text = editorVisible ? "Привязка восстановлена." : nil
        }

        if capture != nil { crosshair.isHidden = true; return }
        let location = room(at: frame.camera.transform.columns.3)
        if candidateRoom != location {
            candidateRoom = location
            candidateSince = frame.timestamp
        } else if frame.timestamp - candidateSince >= 0.25 {
            activeRoom = location
        }
        let current = location == activeRoom ? location : nil
        let roomName = rooms.first { $0.id == current }?.name
        if busy {
            state.text = "Сохраняю уровень…"
        } else if editorVisible {
            if editingRooms {
                state.text=drawingRoom ? "ГРАНИЦА  /  \(draft.count) УГЛ." : (selectedRoom?.name ?? "Комнаты")
            } else if tool==0 {
                state.text="\(selectedIndex.map{caches[$0].name} ?? "Новый тайник")   ·   \(Int(round(boxSize.x*100))) × \(Int(round(boxSize.y*100))) × \(Int(round(boxSize.z*100))) см"
            } else {state.text="СБОР  /  \(caches.count)"} 
        } else {
            state.text = roomName ?? (rooms.isEmpty ? "Уровень ещё пуст" : "Вне отмеченной комнаты")
        }

        let path = UIBezierPath()
        trackedBoxes.removeAll()
        liveFrames = UIBezierPath()
        if presentedViewController == nil && (!editorVisible || tool == 2) { updateCollection(frame); path.append(liveFrames) }
        for item in caches where editorVisible || (current != nil && item.roomID == current && collector.stage(item.id) == .hidden) {
            if trackedBoxes.contains(item.id) {continue}
            if editorVisible && placing && item.id == selectedID && tool==0 { continue }
            guard let anchor = frame.anchors.first(where: { $0.identifier == item.anchorID }),
                  let rect = rectangle(anchor.transform, dimensions: item.size, frame: frame) else { continue }
            if editorVisible && item.id==selectedID && tool==0 {preview.path=UIBezierPath(rect:rect).cgPath} else {path.append(targetCorners(rect))}
        }
        film.path=highlights.cgPath
        outline.path = path.cgPath
        if editingRooms {
            let contour = drawingRoom ? draft : selectedRoom.flatMap { room in
                (room.floorY ?? floorHeight).map { y in room.polygon.map { SIMD3($0.x, y, $0.z) } }
            } ?? []
            let shape=contourPath(contour,frame:frame) ?? UIBezierPath()
            preview.path=shape.cgPath
        } else if editorVisible && tool == 0 && placing,
                  let rect = rectangle(placementTransform(frame), dimensions: boxSize, frame: frame) {
            preview.path = UIBezierPath(rect: rect).cgPath
        }
    }

    private func viewProjection(_ frame: ARFrame) -> simd_float4x4? {
        guard let orientation = view.window?.windowScene?.interfaceOrientation,
              orientation.isLandscape, camera.bounds.width > 0, camera.bounds.height > 0 else { return nil }
        return frame.camera.projectionMatrix(for: orientation, viewportSize: camera.bounds.size,
                                             zNear: 0.02, zFar: 50)
            * frame.camera.viewMatrix(for: orientation)
    }

    private func screenPoint(_ p: SIMD4<Float>) -> CGPoint {
        lens.warp(CGPoint(x: CGFloat(1 + p.x / p.w) * camera.bounds.width / 2,
                y: CGFloat(1 - p.y / p.w) * camera.bounds.height / 2))
    }

    private func contourPath(_ contour: [SIMD3<Float>], frame: ARFrame) -> UIBezierPath? {
        guard !contour.isEmpty, let vp = viewProjection(frame) else { return nil }
        let path = UIBezierPath()
        let points = contour.map { vp * SIMD4($0, 1) }
        for (index, point) in points.enumerated() {
            if point.z > 0 && point.w > 0 {
                let pixel = screenPoint(point)
                path.append(UIBezierPath(ovalIn: CGRect(x: pixel.x - 4, y: pixel.y - 4, width: 8, height: 8)))
            }
            guard index > 0 || points.count >= 3 else { continue }
            var a = points[(index + points.count - 1) % points.count]
            var b = point
            guard a.z > 0 || b.z > 0 else { continue }
            if a.z < 0 { a += (b - a) * (-a.z / (b.z - a.z)) }
            if b.z < 0 { b += (a - b) * (-b.z / (a.z - b.z)) }
            guard a.w > 0 && b.w > 0 else { continue }
            path.move(to: screenPoint(a))
            path.addLine(to: screenPoint(b))
        }
        return path
    }

    private func targetCorners(_ rect:CGRect)->UIBezierPath {
        if !editorVisible {highlights.append(UIBezierPath(rect:rect))}
        let path=UIBezierPath()
        let leg=min(23,min(rect.width,rect.height)*0.28)
        if leg<5 {return UIBezierPath(rect:rect)}
        for x:CGFloat in [-1,1] {
            for y:CGFloat in [-1,1] {
                let p=CGPoint(x:rect.midX+x*rect.width/2,y:rect.midY+y*rect.height/2)
                path.move(to:CGPoint(x:p.x-x*leg,y:p.y))
                path.addLine(to:p)
                path.addLine(to:CGPoint(x:p.x,y:p.y-y*leg))
            }
        }
        return path
    }

    private func rectangle(_ transform: simd_float4x4, dimensions: SIMD3<Float>, frame: ARFrame) -> CGRect? {
        guard let vp = viewProjection(frame) else { return nil }
        let model = vp * transform
        let half = dimensions / 2
        var vertices: [SIMD4<Float>] = []
        for i in 0..<8 {
            vertices.append(model * SIMD4<Float>(
                i & 1 == 0 ? -half.x : half.x,
                i & 2 == 0 ? -half.y : half.y,
                i & 4 == 0 ? -half.z : half.z, 1))
        }
        var clipped = vertices.filter { $0.z >= 0 }
        for i in 0..<8 {
            for bit in [1, 2, 4] where i & bit == 0 {
                let a = vertices[i], b = vertices[i | bit]
                if (a.z < 0) != (b.z < 0) {
                    clipped.append(a + (b - a) * (a.z / (a.z - b.z)))
                }
            }
        }
        let points = clipped.filter { $0.w > 0 }.map(screenPoint)
        guard let left = points.map(\.x).min(), let right = points.map(\.x).max(),
              let top = points.map(\.y).min(), let bottom = points.map(\.y).max() else { return nil }
        let rect = CGRect(x: left, y: top, width: right - left, height: bottom - top)
            .intersection(camera.bounds)
        return rect.isEmpty ? nil : rect
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        failed = true
        state.text = "Ошибка AR: " + error.localizedDescription
    }

    func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }
}

extension HuntController {
    private func rebuildReferences() {
        cartVision.clear()
        referenceImages = Set(hunt.photos.compactMap { $0.imageAnchor() })
        figureFinder.configure(hunt.photos)
    }
    private func applyReferences() {
        rebuildReferences()
        guard let config = camera.session.configuration as? ARWorldTrackingConfiguration else { return }
        guard Set((config.detectionImages ?? []).compactMap(\.name)) != Set(referenceImages.compactMap(\.name)) else { return }
        config.initialWorldMap = nil
        config.detectionImages = referenceImages
        config.maximumNumberOfTrackedImages = 4
        camera.session.run(config)
    }
    private func numbers(_ title:String, message:String, fields:[(String,Int)], action:@escaping ([Int])->Void) {
        let alert = ConsoleDialog(title:title,message:fields.count > 1 ? "Размеры внутри коробки" : message)
        alert.fields=fields
        alert.limit=fields.count > 1 ? 300 : (fields.first?.0 == "Цена" ? 999999 : 200)
        alert.onValues=action
        present(alert,animated:true)
    }

    @objc private func giftOptions() {
        let menu = sheet("Выберите подарок",source:giftMenu)
        for cache in caches {
            menu.addAction(ConsoleAction(title:"\(cache.name) · $\(cache.price ?? 0)",style:.default) { _ in
                self.configureGift(cache)
            })
        }
        if caches.isEmpty { menu.message = "Сначала поставьте тайник в разделе «Тайники»." }
        present(menu,animated:true)
    }
    private func configureGift(_ cache:Cache) {
        let id = cache.id.uuidString
        let menu = sheet(cache.name,source:giftMenu)
        menu.message = "Цена $\(cache.price ?? 0) · образцов \(hunt.photos.filter { $0.owner == id }.count)"
        menu.addAction(ConsoleAction(title:"Задать цену",style:.default) { _ in
            self.numbers("Цена подарка",message:"Ценность в долларах",fields:[("Цена",cache.price ?? 240)]) { v in
                guard let i = self.caches.firstIndex(where:{ $0.id == cache.id }) else { return }
                self.caches[i].price = v[0]; self.saveSetup()
            }
        })
        for (kind,title) in [("figure","Снять фигурку с этого ракурса"),("flat","Снять плоскую грань")] {
            menu.addAction(ConsoleAction(title:title,style:.default) { _ in
                self.photoWidth(id,kind:kind,initial:max(1,Int((kind == "figure" ? max(cache.size.x,cache.size.y) : cache.size.x)*100)))
            })
        }
        if hunt.photos.contains(where:{ $0.owner == id }) {
            menu.addAction(ConsoleAction(title:"Очистить образцы",style:.destructive) { _ in self.removeSamples(id) })
        }
        present(menu,animated:true)
    }
    private func removeSamples(_ owner:String) {
        let a = ConsoleDialog(title:"Очистить образцы?",message:"Можно будет снять заново.",preferredStyle:.alert)
        a.addAction(ConsoleAction(title:"Отмена",style:.cancel))
        a.addAction(ConsoleAction(title:"Очистить",style:.destructive) { _ in
            self.hunt.photos.removeAll { $0.owner == owner }; self.applyReferences(); self.saveSetup()
        })
        present(a,animated:true)
    }
    @objc private func cartOptions() {
        let menu = sheet("Подвижная тележка",source:cartMenu)
        let size = hunt.cart
        menu.message = "Размеры внутри: \(Int(round(size.x*100))) × \(Int(round(size.y*100))) × \(Int(round(size.z*100))) см. Наведите камеру сверху под углом, чтобы видеть четыре края коробки."
        menu.addAction(ConsoleAction(title:"Размеры коробки",style:.default) { _ in
            self.numbers("Размеры внутри, см",message:"Сверху вниз: ширина, высота, глубина.",fields:[
                ("Ширина",Int(round(size.x*100))),("Высота",Int(round(size.y*100))),("Глубина",Int(round(size.z*100)))]) { v in
                guard v.allSatisfy({ $0 <= 300 }) else { self.hint.text = "Размер коробки — до 300 см."; return }
                self.hunt.rimEnabled=true; self.cartVision.clear()
                self.hunt.cart = SIMD3(Float(v[0]),Float(v[1]),Float(v[2])) / 100
                self.saveSetup()
            }
        })
        menu.addAction(ConsoleAction(title:"Искать по форме коробки",style:.default){ _ in
            self.hunt.rimEnabled=true;self.cartVision.clear();self.saveSetup()
            self.hint.text="Покажите весь верхний край коробки."
        })
        for (kind,title) in [("front","Снять переднюю или заднюю стенку"),("side","Снять левую или правую стенку")] {
            menu.addAction(ConsoleAction(title:title,style:.default) { _ in self.photoWidth("cart",kind:kind,initial:8) })
        }
        if hunt.photos.contains(where:{ $0.owner == "cart" }) {
            menu.addAction(ConsoleAction(title:"Очистить фото тележки",style:.destructive) { _ in self.removeSamples("cart") })
        }
        menu.addAction(ConsoleAction(title:"Начать игру заново",style:.destructive) { _ in
            let a = ConsoleDialog(title:"Сбросить сбор подарков?",message:"Комнаты, тайники и фото сохранятся.",preferredStyle:.alert)
            a.addAction(ConsoleAction(title:"Отмена",style:.cancel))
            a.addAction(ConsoleAction(title:"Сбросить счёт",style:.destructive) { _ in self.collector.reset() })
            self.present(a,animated:true)
        })
        present(menu,animated:true)
    }
    private func photoWidth(_ owner:String,kind:String,initial:Int) {
        guard hunt.photos.filter({ $0.owner == owner }).count < 8 else { hint.text = "Уже добавлено 8 ракурсов."; return }
        numbers("Ширина кадра в сантиметрах",message:kind == "figure" ? "Введите размер стороны квадрата, в который вписывается фигурка с этого ракурса." : "Введите реальную ширину квадратного участка с узнаваемым рисунком. Он должен заполнить рамку.",fields:[("Сантиметры",initial)]) { v in
            guard v[0] <= 200 else { self.hint.text = "Укажите ширину до 200 см."; return }
            self.capture = CapturePlan(owner:owner,width:Float(v[0])/100,kind:kind)
            self.panel.isHidden = true
            self.editor.configuration?.title = "Отмена"
            let side = min(self.camera.bounds.width,self.camera.bounds.height)*0.46
            self.captureGuide.frame = CGRect(x:self.camera.bounds.midX-side/2,y:self.camera.bounds.midY-side/2,width:side,height:side)
            self.shoot.frame = CGRect(x:self.camera.bounds.midX-50,y:self.captureGuide.frame.maxY+6,width:100,height:32)
            self.captureGuide.isHidden = false; self.shoot.isHidden = false
            self.hint.text = owner == "cart" ? "Центр рамки — середина вертикальной стенки. Снимайте прямо." : "Заполните квадрат предметом и нажмите «Снять»."
        }
    }
    private func endCapture() {
        capture = nil; captureGuide.isHidden = true; shoot.isHidden = true
        panel.isHidden = false; editor.configuration?.title = "Игрок"; changeSection()
    }
    @objc private func takeReference() {
        guard !busy,let plan = capture, let frame = trackedFrame(), let orientation = view.window?.windowScene?.interfaceOrientation else { return }
        let size = camera.bounds.size
        let box = captureGuide.frame
        let unit = CGRect(x:box.minX/size.width,y:box.minY/size.height,width:box.width/size.width,height:box.height/size.height)
        let sensor = unit.applying(frame.displayTransform(for:orientation,viewportSize:size).inverted()).standardized
        let img = CIImage(cvPixelBuffer:frame.capturedImage)
        let extent = img.extent
        let rect = CGRect(x:sensor.minX*extent.width,y:(1-sensor.maxY)*extent.height,width:sensor.width*extent.width,height:sensor.height*extent.height)
        busy=true
        shoot.isEnabled=false
        editor.isEnabled=false
        hint.text="Обрабатываю снимок…"
        let context=imageContext
        photoWorker.async { [weak self] in
            let data=context.createCGImage(img,from:rect).flatMap{UIImage(cgImage:$0).jpegData(compressionQuality:0.88)}
            DispatchQueue.main.async {
                guard let self else{return}
                self.busy=false
                self.shoot.isEnabled=true
                guard let data else {self.hint.text="Не удалось обработать кадр. Повторите снимок.";return}
                self.finishPhoto(HuntPhoto(owner:plan.owner,width:plan.width,jpeg:data,kind:plan.kind))
            }
        }
    }

    private func finishPhoto(_ photo:HuntPhoto) {
        endCapture()
        func accept() {
            hunt.photos.append(photo); applyReferences(); saveSetup()
        }
        if let reference = photo.imageAnchor() {
            busy = true
            reference.validate { error in DispatchQueue.main.async {
                self.busy = false
                if error != nil { self.hint.text = "Мало различимых деталей. Снимите другой рисунок или грань."; return }
                accept()
            } }
        } else { accept() }
    }


    private func badge(_ key:String, text:String, at point:SIMD3<Float>, projection:simd_float4x4) {
        let clip = projection * SIMD4(point,1)
        guard clip.w > 0, clip.z >= 0 else { return }
        let pixel = screenPoint(clip)
        guard camera.bounds.contains(pixel) else { return }
        let label: UILabel
        if let existing = badges[key] { label = existing }
        else {
            label = UILabel()
            label.font=huntFont(26,.heavy)
            label.textColor = key == "cart" ? UIColor(red:0.64,green:1,blue:0.37,alpha:1) : .systemYellow
            label.shadowColor = .black;label.shadowOffset=CGSize(width:1,height:2)
            glow(label,.black,4)
            camera.addSubview(label); badges[key] = label
        }
        label.text = "  \(text)  "; label.sizeToFit()
        label.center = pixel; label.isHidden = false
    }

    private func updateCollection(_ frame: ARFrame) {
        guard !busy, let projection = viewProjection(frame) else { return }
        var poses: [String:GiftPose] = [:]
        var cart: CartPose?
        var homes: [UUID:SIMD3<Float>] = [:]
        for anchor in frame.anchors {
            let t = anchor.transform.columns.3
            let world = SIMD3(t.x,t.y,t.z)
            if let image = anchor as? ARImageAnchor {
                guard image.isTracked, let sample = hunt.photos.first(where:{ $0.id.uuidString == image.referenceImage.name }) else { continue }
                if sample.owner == "cart" {
                    if cart == nil { cart = CartPose(image,kind:sample.kind,dimensions:hunt.cart) }
                } else { poses[sample.owner] = GiftPose(position:world,time:frame.timestamp) }
            } else { homes[anchor.identifier] = world }
        }
        let useRim = hunt.rimEnabled ?? hunt.photos.contains(where:{$0.owner=="cart"})
        if useRim {
            cartVision.update(frame,size:hunt.cart)
            if cart == nil,let observed=cartVision.result,frame.timestamp-observed.1 < 0.35 { cart=observed.0 }
        }
        let trackingCart=useRim || hunt.photos.contains(where:{$0.owner=="cart"})
        if trackingCart && editorVisible { hint.text = cart == nil ? "Поиск тележки · покажите открытый верх коробки" : "Тележка в кадре" }
        else if cart != nil && !cartVisible { hint.text=nil }
        cartVisible=cart != nil
        var seeds: [String:CGRect] = [:]
        let inverse = frame.camera.transform.inverse
        let k = frame.camera.intrinsics
        for item in caches where collector.stage(item.id) == .hidden {
            guard let home = homes[item.anchorID], hunt.photos.contains(where:{ $0.kind == "figure" && $0.owner == item.id.uuidString }) else { continue }
            let p = inverse * SIMD4(home,1)
            guard p.z < -0.05 else { continue }
            let width=hunt.photos.first{$0.kind=="figure" && $0.owner==item.id.uuidString}?.width ?? max(item.size.x,item.size.y)
            let span = CGFloat(width*k.columns.0.x / -p.z)
            let x = CGFloat(k.columns.2.x + p.x*k.columns.0.x / -p.z)
            let y = CGFloat(k.columns.2.y - p.y*k.columns.1.y / -p.z)
            seeds[item.id.uuidString] = CGRect(x:x-span/2,y:y-span/2,width:span,height:span)
        }
        let allowed=Set(caches.filter { item in
            collector.stage(item.id) == .carried || (collector.stage(item.id) == .hidden && (editorVisible || (activeRoom != nil && activeRoom==item.roomID)))
        }.map{$0.id.uuidString})
        figureFinder.search(frame,seeds:seeds,allowed:allowed)
        for (key,pose) in figureFinder.poses where allowed.contains(key) && poses[key] == nil && frame.timestamp-pose.time < 0.34 {
            poses[key] = pose
        }
        var total = 0, delivered = 0, done = 0
        var nearest:Float?
        var dots=[CGPoint]()
        let t=frame.camera.transform.columns.3
        let eye=SIMD3<Float>(t.x,t.y,t.z)
        for cache in caches {
            let value = cache.price ?? 0
            total += value
            let id = cache.id.uuidString
            let pose = poses[id]
            if !editorVisible {collector.observe(cache.id,pose:pose,home:homes[cache.anchorID],
                              threshold:max(0.055,min(0.115,max(cache.size.x,cache.size.y)*0.48)),cart:cart)}
            if !editorVisible {
                let observedRoom=pose.flatMap { p in rooms.first{$0.contains(FloorPoint(p.position))} }
                collector.updateSpot(cache.id,pose,floor:observedRoom?.floorY ?? floorHeight,height:cache.size.y)
            }
            switch collector.stage(cache.id) {
            case .delivered: delivered += value; done += 1
            case .carried:
                let resting=collector.spot(cache.id).flatMap { p -> SIMD3<Float>? in
                    guard let here=activeRoom,room(at:SIMD4(p,1)) == here else{return nil}
                    return p
                }
                if let p = pose?.position ?? resting {
                    var transform = matrix_identity_float4x4; transform.columns.3 = SIMD4(p,1)
                    if let rect = rectangle(transform,dimensions:cache.size,frame:frame) { liveFrames.append(targetCorners(rect)) }
                    badge(id,text:"$\(value)",at:p + SIMD3(0,cache.size.y/2+0.025,0),projection:projection)
                }
            case .hidden:
                if let here=activeRoom,cache.roomID==here,let world=homes[cache.anchorID] {
                    nearest=min(nearest ?? .infinity,simd_distance(eye,world))
                    dots.append(CGPoint(x:CGFloat(world.x),y:CGFloat(world.z)))
                }
                if let p=pose {
                    var box=matrix_identity_float4x4;box.columns.3=SIMD4(p.position,1)
                    if let rect=rectangle(box,dimensions:cache.size,frame:frame) {
                        liveFrames.append(targetCorners(rect));trackedBoxes.insert(cache.id)
                    }
                    if editorVisible {badge(id,text:"ВИЖУ",at:p.position+SIMD3(0,cache.size.y/2+0.025,0),projection:projection)}
                } else if editorVisible,let home=homes[cache.anchorID] {
                    let hasPhoto=hunt.photos.contains{$0.owner==id}
                    badge(id,text:hasPhoto ? "ИЩУ" : "НЕТ ФОТО",at:home+SIMD3(0,cache.size.y/2+0.025,0),projection:projection)
                }
            }
        }
        if !editorVisible {
            hud.update(delivered,total,done,caches.count,nearest)
            if !hud.board.isHidden {
                let paths=rooms.map{r in r.polygon.map{CGPoint(x:CGFloat($0.x),y:CGFloat($0.z))}}
                hud.plan(paths,CGPoint(x:CGFloat(t.x),y:CGFloat(t.z)),dots,frame.timestamp)
            }
        }
        if let cart = cart {
            badge("cart",text:"\(delivered)/\(total)",at:cart.center + SIMD3(0,cart.size.y/2+0.045,0),projection:projection)
        }
    }
}

private struct SavedSetup:Codable {let hunt:HuntSetup;let prices:[String:Int]}
extension HuntController {
    private var previousFile:URL{ documents.appendingPathComponent("apartment.previous.quest") }
    private var setupFile:URL{ documents.appendingPathComponent("gift-setup.plist") }
    private func readLevel(_ url:URL)throws->(SavedLevel,ARWorldMap){
        let level=try PropertyListDecoder().decode(SavedLevel.self,from:Data(contentsOf:url))
        let map=try decodeMap(level.worldMap)
        guard level.version==1,Set(level.caches.map(\.anchorID)).isSubset(of:Set(map.anchors.map(\.identifier))) else{throw CocoaError(.fileReadCorruptFile)}
        return (level,map)
    }
    private func openLevel()throws->(SavedLevel,ARWorldMap){
        do {let pair=try readLevel(levelFile);usingBackup=false;return pair}
        catch {guard FileManager.default.fileExists(atPath:previousFile.path) else{throw error}
            let pair=try readLevel(previousFile);usingBackup=true;return pair}
    }
    private func writeLevel(_ level:SavedLevel)throws{
        let data=try PropertyListEncoder().encode(level)
        if !usingBackup,FileManager.default.fileExists(atPath:levelFile.path){
            try Data(contentsOf:levelFile).write(to:previousFile,options:.atomic)
        }
        try data.write(to:levelFile,options:[.atomic,.completeFileProtection]);usingBackup=false
    }
    private func restoreSetup(){
        guard let data=try? Data(contentsOf:setupFile),let setup=try? PropertyListDecoder().decode(SavedSetup.self,from:data) else{return}
        hunt=setup.hunt
        for i in caches.indices { if let price=setup.prices[caches[i].id.uuidString]{caches[i].price=price} }
    }
    private func saveSetup(){
        let prices=Dictionary(uniqueKeysWithValues:caches.compactMap{c in c.price.map{(c.id.uuidString,$0)}})
        do {let data=try PropertyListEncoder().encode(SavedSetup(hunt:hunt,prices:prices))
            try data.write(to:setupFile,options:[.atomic,.completeFileProtection])
            hint.text="Настройки сбора сохранены."
        } catch {markChanged();hint.text=error.localizedDescription}
    }
    @objc private func levelOptions(){
        let menu=sheet("Уровень",source:modeButton)
        if caches.count>=2,baseMap != nil {
            menu.addAction(ConsoleAction(title:"Совместить разметку по двум тайникам",style:.default){_ in self.chooseAlignmentPoints()})
        }
        if FileManager.default.fileExists(atPath:previousFile.path){
            menu.addAction(ConsoleAction(title:"Открыть предыдущую разметку",style:.default){ _ in
                let confirm=ConsoleDialog(title:"Вернуть предыдущую разметку?",message:"Настройки тележки и цены сохранятся. Текущая разметка останется в резервной копии.")
                confirm.addAction(ConsoleAction(title:"Отмена",style:.cancel))
                confirm.addAction(ConsoleAction(title:"Восстановить",style:.default){ _ in
                    do {let (old,_)=try self.readLevel(self.previousFile);try self.writeLevel(old)
                        self.failed=false;self.dirty=false;self.draft.removeAll();self.floorHeight=nil;self.selectCache(nil);self.loadSession()
                    } catch {self.hint.text=error.localizedDescription}
                });self.present(confirm,animated:false)
            })
        }
        menu.addAction(ConsoleAction(title:"Очистить уровень",style:.destructive){ _ in self.confirmReset() })
        present(menu,animated:false)
    }
}

#if targetEnvironment(simulator)
extension HuntController {
    private func reviewPickup()->Bool {
        let c=GiftCollector(),id=UUID()
        let home=SIMD3<Float>(0,1,-1)
        func see(_ movement:Float,_ time:TimeInterval) {
            let pose=GiftPose(position:home+SIMD3(0,0.12,0),time:time,movement:movement)
            c.observe(id,pose:pose,home:home,threshold:0.06,cart:nil)
        }
        see(0,1);see(0,1.3)
        guard c.stage(id) == .hidden else{return false}
        see(0.10,1.4);see(0.10,1.4)
        guard c.stage(id) == .hidden else{return false}
        c.observe(id,pose:nil,home:home,threshold:0.06,cart:nil)
        see(0.12,1.62)
        return c.stage(id) == .carried
    }

    private func reviewRoomChecks()->Bool {
        let json = #"{"id":"00000000-0000-0000-0000-000000000001","name":"A","floorY":0,"polygon":[{"x":0,"z":0},{"x":4,"z":0},{"x":4,"z":2},{"x":2,"z":2},{"x":2,"z":4},{"x":0,"z":4}]}"#
        do {
            var room=try JSONDecoder().decode(Room.self,from:Data(json.utf8))
            guard room.passages == nil,room.contains(FloorPoint(SIMD3(1,0,1))),
                  !room.contains(FloorPoint(SIMD3(3,0,3))) else{return false}
            let origin=SIMD2<Float>(1,1)
            for direction:SIMD2<Float> in [SIMD2(1,0),SIMD2(0,1),SIMD2(-1,0),SIMD2(0,-1),SIMD2(1,0.65)] {
                guard let hit=room.wallHit(origin,direction) else{return false}
                let back=hit.0-direction*0.01,front=hit.0+direction*0.01
                guard room.contains(FloorPoint(SIMD3(back.x,0,back.y))),
                      !room.contains(FloorPoint(SIMD3(front.x,0,front.y))) else{return false}
            }
            room.passages=[Passage(center:FloorPoint(SIMD3(4,0,1)),width:0.9,height:2.1)]
            let data=try JSONEncoder().encode(room)
            let restored=try JSONDecoder().decode(Room.self,from:data)
            return restored.passages?.first?.width == 0.9 && restored.polygon.count == 6
        } catch {return false}
    }

    private func previewRoom(){
        // Deterministic scenery for layout screenshots. Never used with the device camera.
        let scene=SCNScene();scene.background.contents=UIColor(red:0.31,green:0.29,blue:0.26,alpha:1)
        func box(_ size:SCNVector3,_ position:SCNVector3,_ color:UIColor){
            let g=SCNBox(width:CGFloat(size.x),height:CGFloat(size.y),length:CGFloat(size.z),chamferRadius:0.008)
            g.firstMaterial?.diffuse.contents=color
            let n=SCNNode(geometry:g);n.position=position;scene.rootNode.addChildNode(n)
        }
        let wood=UIColor(red:0.37,green:0.25,blue:0.16,alpha:1)
        for i in -12...12{box(SCNVector3(0.39,0.07,8),SCNVector3(Float(i)*0.4,-0.05,0),wood)}
        box(SCNVector3(8,3,0.12),SCNVector3(0,1.5,-2.5),.lightGray)
        box(SCNVector3(1.4,0.45,0.65),SCNVector3(-1,0.28,-1),.darkGray)
        box(SCNVector3(1.4,0.7,0.18),SCNVector3(-1,0.65,-1.3),.darkGray)
        let paper=UIColor(red:0.71,green:0.52,blue:0.32,alpha:1)
        for x:Float in [0.35,0.9]{box(SCNVector3(0.03,0.38,0.48),SCNVector3(x,0.19,-0.6),paper)}
        for z:Float in [-0.84,-0.36]{box(SCNVector3(0.58,0.38,0.03),SCNVector3(0.625,0.19,z),paper)}
        let viewpoint=SCNNode();viewpoint.camera=SCNCamera();viewpoint.camera?.fieldOfView=67
        viewpoint.position=SCNVector3(0.2,1.3,1.7);viewpoint.look(at:SCNVector3(0,0.35,-0.6));scene.rootNode.addChildNode(viewpoint)
        let render=SCNView(frame:camera.bounds);render.autoresizingMask=[.flexibleWidth,.flexibleHeight];render.scene=scene;render.pointOfView=viewpoint;render.autoenablesDefaultLighting=true
        camera.insertSubview(render,at:0)
    }
}
#endif

private struct AlignmentSession {
    let names:[String]
    let points:[SIMD3<Float>]
    let anchors:[ARAnchor]
    var firstWorld:SIMD3<Float>?
}
extension HuntController {
    private func chooseAlignmentPoints(){
        guard !dirty,let data=baseMap,let map=try? decodeMap(data) else {hint.text="Сначала сохраните изменения уровня.";return}
        let saved=Dictionary(uniqueKeysWithValues:map.anchors.map{($0.identifier,$0)})
        let supported=caches.compactMap{c -> (Cache,SIMD3<Float>)? in
            guard let t=saved[c.anchorID]?.transform.columns.3 else{return nil}
            return (c,SIMD3(t.x,t.y,t.z))
        }
        func list(_ first:(Cache,SIMD3<Float>)?){
            let menu=sheet(first==nil ? "Первый знакомый тайник" : "Второй знакомый тайник",source:modeButton)
            menu.message="Выберите места, которые помните. Нужны две точки минимум в полуметре друг от друга."
            for item in supported {
                if let f=first,simd_distance(SIMD2(f.1.x,f.1.z),SIMD2(item.1.x,item.1.z))<0.5 {continue}
                menu.addAction(ConsoleAction(title:item.0.name,style:.default){_ in
                    guard let f=first else{list(item);return}
                    let ids=Set(self.caches.map(\.anchorID))
                    self.alignment=AlignmentSession(names:[f.0.name,item.0.name],points:[f.1,item.1],anchors:map.anchors.filter{ids.contains($0.identifier)})
                    self.panel.isHidden=true;self.toolsDock.isHidden=true;self.editor.configuration?.title="Отмена"
                    self.restoring=false;self.failed=false;self.activeRoom=nil;self.candidateRoom=nil
                    let cfg=ARWorldTrackingConfiguration();CameraRate.select(cfg);cfg.worldAlignment = .gravity;cfg.planeDetection=[.horizontal]
                    cfg.detectionImages=self.referenceImages;cfg.maximumNumberOfTrackedImages=4
                    self.camera.session.run(cfg,options:[.resetTracking,.removeExistingAnchors])
                })
            }
            present(menu,animated:false)
        }
        list(nil)
    }
    @objc private func recordAlignment(){
        guard var a=alignment,let frame=trackedFrame() else{return}
        let t=frame.camera.transform.columns.3
        let actual=SIMD3(t.x,t.y,t.z)
        guard let start=a.firstWorld else{a.firstWorld=actual;alignment=a;return}
        let old=a.points[1]-a.points[0],new=actual-start
        let oldXZ=SIMD2(old.x,old.z),newXZ=SIMD2(new.x,new.z)
        guard abs(simd_length(oldXZ)-simd_length(newXZ))<max(0.18,simd_length(oldXZ)*0.12),abs(old.y-new.y)<0.20 else{
            let d=ConsoleDialog(title:"Точки не совпали",message:"Расстояние или высота отличаются от сохранённых. Проверьте прежние места обоих тайников.")
            d.addAction(ConsoleAction(title:"Отметить заново",style:.default){_ in self.alignment?.firstWorld=nil})
            present(d,animated:false);return
        }
        let angle=atan2(old.z,old.x)-atan2(new.z,new.x)
        var mapping=simd_float4x4(simd_quatf(angle:angle,axis:SIMD3(0,1,0)))
        let rp=mapping*SIMD4(a.points[0],1)
        mapping.columns.3=SIMD4(start-SIMD3(rp.x,rp.y,rp.z),1)
        camera.session.setWorldOrigin(relativeTransform:mapping)
        for anchor in a.anchors {camera.session.add(anchor:anchor)}
        baseMap=nil;alignment=nil;alignButton.isHidden=true;floorHeight=nil
        collector.clearTransient();cartVision.clear();panel.isHidden=false;tool=0
        editor.configuration?.title="Игрок";changeSection();markChanged()
        hint.text="Проверьте рамки. Если они совпали, сохраните уровень."
    }
}
