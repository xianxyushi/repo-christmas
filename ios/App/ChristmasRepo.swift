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

private struct Room: Codable {
    let id: UUID
    let name: String
    let floorY: Float?
    let polygon: [FloorPoint]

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
    private let figureFinder = FigureFinder()
    private let imageContext = CIContext()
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
    private let camera = ARSCNView()
    private let outline = CAShapeLayer()
    private let preview = CAShapeLayer()
    private let crosshair = UILabel()
    private let state = UILabel()
    private let hint = UILabel()
    private let panel = UIStackView()
    private let cacheControls = UIStackView()
    private let roomControls = UIStackView()
    private let section = UISegmentedControl(items: ["Тайники", "Комнаты", "Сбор"])
    private let setting = UISegmentedControl(items: ["Дал.", "Вбок", "Вверх", "Шир.", "Выс.", "Глуб."])
    private let slider = UISlider()
    private let sliderLabel = UILabel()
    private let editor = UIButton(type: .system)
    private let place = UIButton(type: .system)
    private let choose = UIButton(type: .system)
    private let assign = UIButton(type: .system)
    private let floorButton = UIButton(type: .system)
    private let corner = UIButton(type: .system)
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
    private var editingRooms: Bool { editorVisible && section.selectedSegmentIndex == 1 }
    private var selectedIndex: Int? { caches.firstIndex { $0.id == selectedID } }
    private var documents: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    }
    private var levelFile: URL { documents.appendingPathComponent("apartment.quest") }
    private var oldMapFile: URL { documents.appendingPathComponent("apartment.worldmap") }
    private var adjustment: Adjustment {
        Adjustment(rawValue: setting.selectedSegmentIndex) ?? .distance
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        camera.frame = view.bounds
        camera.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        camera.scene = SCNScene()
        camera.automaticallyUpdatesLighting = false
        camera.session.delegate = self
        camera.session.delegateQueue = .main
        view.addSubview(camera)

        for (layer, color) in [(outline, UIColor.systemYellow), (preview, UIColor.cyan)] {
            layer.fillColor = UIColor.clear.cgColor
            layer.strokeColor = color.cgColor
            layer.lineWidth = 3
            camera.layer.addSublayer(layer)
        }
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
        loadSession()
        let link = CADisplayLink(target: self, selector: #selector(refresh))
        link.preferredFramesPerSecond = 30
        link.add(to: .main, forMode: .common)
        clock = link
    }

    private func buildControls() {
        crosshair.text = "+"
        crosshair.font = .monospacedSystemFont(ofSize: 24, weight: .medium)
        for label in [crosshair, state, hint, sliderLabel] {
            label.textColor = .white
        }
        state.font = .preferredFont(forTextStyle: .headline)
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.numberOfLines = 0
        sliderLabel.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        let labels = stack([state, hint], axis: .vertical)
        labels.backgroundColor = UIColor.black.withAlphaComponent(0.8)
        labels.isLayoutMarginsRelativeArrangement = true
        labels.directionalLayoutMargins = .init(top: 6, leading: 8, bottom: 6, trailing: 8)
        labels.layer.cornerRadius = 8

        button(editor, "Редактор", #selector(toggleEditor))
        button(place, "Поставить", #selector(placeCache))
        button(choose, "Список тайников", #selector(chooseCache))
        button(assign, "Комната", #selector(assignRoom))
        button(floorButton, "Задать пол", #selector(setFloor))
        button(corner, "Отметить точку границы", #selector(addCorner))
        button(roomList, "Комнаты", #selector(chooseRoom))
        button(finishRoom, "Замкнуть", #selector(addRoom))
        button(undo, "Убрать угол", #selector(removeCorner))
        button(save, "Сохранить уровень", #selector(saveLevel))
        let reset = UIButton(type: .system)
        button(reset, "Сброс", #selector(confirmReset))

        section.selectedSegmentIndex = 0
        section.addTarget(self, action: #selector(changeSection), for: .valueChanged)
        setting.selectedSegmentIndex = 0
        setting.addTarget(self, action: #selector(updateSlider), for: .valueChanged)
        slider.addTarget(self, action: #selector(changeAdjustment), for: .valueChanged)
        slider.accessibilityLabel = "Значение параметра"
        configure(cacheControls, with: [choose, setting, sliderLabel, slider, stack([place, assign])])
        configure(roomControls, with: [roomList, floorButton, corner, stack([undo, finishRoom])])
        button(giftMenu, "Подарки и цены", #selector(giftOptions))
        button(cartMenu, "Тележка", #selector(cartOptions))
        configure(huntControls, with: [giftMenu, cartMenu])
        configure(panel, with: [section, cacheControls, roomControls, huntControls, stack([save, reset])])
        panel.isLayoutMarginsRelativeArrangement = true
        panel.directionalLayoutMargins = .init(top: 8, leading: 8, bottom: 8, trailing: 8)
        panel.backgroundColor = UIColor.black.withAlphaComponent(0.82)
        panel.layer.cornerRadius = 10
        panel.isHidden = true

        for item in [crosshair as UIView, labels, editor, panel] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            crosshair.centerXAnchor.constraint(equalTo: camera.centerXAnchor),
            crosshair.centerYAnchor.constraint(equalTo: camera.centerYAnchor),
            labels.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            labels.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 8),
            labels.trailingAnchor.constraint(lessThanOrEqualTo: editor.leadingAnchor, constant: -8),
            editor.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            editor.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -8),
            panel.trailingAnchor.constraint(equalTo: editor.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -8),
            panel.topAnchor.constraint(greaterThanOrEqualTo: editor.bottomAnchor, constant: 4),
            panel.widthAnchor.constraint(equalToConstant: 242)
        ])
        changeSection()
    }

    private func button(_ button: UIButton, _ title: String, _ action: Selector) {
        var config = UIButton.Configuration.filled()
        config.buttonSize = .small
        config.title = title
        config.baseBackgroundColor = UIColor(white: 0.2, alpha: 1)
        config.baseForegroundColor = .white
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
        config.worldAlignment = .gravity
        config.planeDetection = [.horizontal]
        do {
            if FileManager.default.fileExists(atPath: levelFile.path) {
                let level = try PropertyListDecoder().decode(SavedLevel.self, from: Data(contentsOf: levelFile))
                let map = try decodeMap(level.worldMap)
                let anchors = Set(map.anchors.map(\.identifier))
                guard level.version == 1, level.caches.allSatisfy({ anchors.contains($0.anchorID) }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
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
        if capture != nil { endCapture(); return }
        collector.clearTransient()
        panel.isHidden.toggle()
        editor.configuration?.title = editorVisible ? "Игрок" : "Редактор"
        changeSection()
    }

    @objc private func changeSection() {
        let roomSection = section.selectedSegmentIndex == 1
        cacheControls.isHidden = section.selectedSegmentIndex != 0
        huntControls.isHidden = section.selectedSegmentIndex != 2
        roomControls.isHidden = !roomSection
        if editingRooms {
            hint.text = floorHeight == nil
                ? "Наведите крест на видимый пол и нажмите «Задать пол»."
                : "Отметьте точки вдоль границы комнаты по порядку, затем нажмите «Замкнуть»."
        } else if editorVisible {
            hint.text = "Наведите крест на тайник и настройте рамку."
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
        sliderLabel.text = "\(adjustment.label) · \(centimeters) см"
        slider.accessibilityValue = "\(centimeters) см"
        slider.isEnabled = !busy && (placing || !adjustment.changesPosition)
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
        hint.text = "Тайник поставлен. Можно изменить размер или назначить комнату."
        markChanged()
        updateSlider()
    }

    @objc private func chooseCache() {
        let menu = sheet("Тайники", source: choose)
        menu.addAction(UIAlertAction(title: "Новый тайник", style: .default) { [weak self] _ in
            self?.selectCache(nil)
        })
        for cache in caches {
            menu.addAction(UIAlertAction(title: cache.name, style: .default) { [weak self] _ in
                self?.selectCache(cache)
            })
        }
        if selectedID != nil {
            menu.addAction(UIAlertAction(title: "Удалить выбранный", style: .destructive) { [weak self] _ in
                self?.removeSelectedCache()
            })
        }
        present(menu, animated: true)
    }

    private func selectCache(_ cache: Cache?) {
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
            menu.addAction(UIAlertAction(title: room.name, style: .default) { [weak self] _ in
                guard let self = self, let index = self.selectedIndex else { return }
                self.caches[index].roomID = room.id
                self.markChanged()
            })
        }
        present(menu, animated: true)
    }

    private func sheet(_ title: String, source: UIButton) -> UIAlertController {
        let menu = UIAlertController(title: title, message: nil, preferredStyle: .actionSheet)
        menu.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        menu.popoverPresentationController?.sourceView = source
        menu.popoverPresentationController?.sourceRect = source.bounds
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
        hint.text = "Пол задан. Наводитесь на границу комнаты, в том числе за мебелью."
    }

    @objc private func addCorner() {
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
        hint.text = "Отмечено точек · \(draft.count). Продолжайте по периметру."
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
        let room = Room(id: selectedRoomID ?? UUID(), name: name, floorY: floorHeight, polygon: points)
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
        hint.text = "\(name) · контур замкнут."
        markChanged()
    }

    @objc private func chooseRoom() {
        let menu = sheet("Комнаты", source: roomList)
        func select(_ room: Room?) {
            func apply() {
                self.draft.removeAll()
                self.selectedRoomID = room?.id
                self.drawingRoom = room == nil
                self.hint.text = room == nil ? "Отметьте углы по порядку и нажмите «Замкнуть»." : "Контур выбран. Откройте список для редактирования."
            }
            guard !self.draft.isEmpty else { apply(); return }
            let alert = UIAlertController(title: "Отбросить незавершённый контур?", message: nil, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Продолжить разметку", style: .cancel))
            alert.addAction(UIAlertAction(title: "Отбросить", style: .destructive) { _ in apply() })
            self.present(alert, animated: true)
        }
        for room in rooms {
            menu.addAction(UIAlertAction(title: room.name, style: .default) { _ in select(room) })
        }
        menu.addAction(UIAlertAction(title: "Новая комната", style: .default) { _ in select(nil) })
        if let room = selectedRoom, !drawingRoom {
            menu.addAction(UIAlertAction(title: "Изменить контур", style: .default) { _ in
                guard let y = room.floorY ?? self.floorHeight else {
                    self.hint.text = "Задайте пол, затем выберите «Изменить контур»."
                    return
                }
                self.floorHeight = y
                self.draft = room.polygon.map { SIMD3($0.x, y, $0.z) }
                self.drawingRoom = true
                self.hint.text = "Уберите последние углы и поставьте новые. Нажмите «Замкнуть»."
            })
            menu.addAction(UIAlertAction(title: "Удалить " + room.name, style: .destructive) { _ in
                let alert = UIAlertController(title: "Удалить " + room.name + "?", message: "Тайники останутся на своих местах.", preferredStyle: .alert)
                alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
                alert.addAction(UIAlertAction(title: "Удалить", style: .destructive) { _ in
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
        save.configuration?.title = dirty ? "Сохранить уровень •" : "Сохранить уровень"
    }

    private func mappingReady(_ frame: ARFrame) -> Bool {
        frame.worldMappingStatus == .mapped || frame.worldMappingStatus == .extending
    }

    @objc private func saveLevel() {
        guard !restoring, !busy, let frame = trackedFrame(), mappingReady(frame) else { return }
        guard draft.isEmpty else {
            hint.text = "Завершите или уберите черновик комнаты перед сохранением."
            return
        }
        let savedHunt = hunt
        let savedRooms = rooms
        let savedCaches = caches
        let ids = Set(savedCaches.map(\.anchorID))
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
                    let store = try PropertyListEncoder().encode(level)
                    try store.write(to: self.levelFile, options: [.atomic, .completeFileProtection])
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
        let alert = UIAlertController(title: "Очистить уровень?",
            message: "Тайники, комнаты и сохранённая привязка будут удалены.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        alert.addAction(UIAlertAction(title: "Очистить", style: .destructive) { [weak self] _ in
            guard let self = self else { return }
            do {
                for file in [self.oldMapFile, self.levelFile] where FileManager.default.fileExists(atPath: file.path) {
                    try FileManager.default.removeItem(at: file)
                }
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
        for badge in badges.values { badge.isHidden = true }
        outline.path = nil
        preview.path = nil
        let frame = trackedFrame()
        let ready = frame != nil && !restoring && !busy
        crosshair.isHidden = !editorVisible || !ready || (!placing && !editingRooms)
        editor.isEnabled = !busy
        choose.isEnabled = ready
        place.isEnabled = ready
        assign.isEnabled = ready && selectedIndex != nil && !rooms.isEmpty
        floorButton.isEnabled = ready && draft.isEmpty
        roomList.isEnabled = ready
        roomList.configuration?.title = (selectedRoom?.name ?? "Новая комната") + " ▾"
        corner.isEnabled = ready && drawingRoom && floorHeight != nil
        finishRoom.isEnabled = ready && draft.count >= 3
        undo.isEnabled = ready && !draft.isEmpty
        save.isEnabled = ready && frame.map(mappingReady) == true
        slider.isEnabled = ready && (placing || !adjustment.changesPosition)
        let cache = selectedIndex.map { caches[$0] }
        let assigned = rooms.first { $0.id == cache?.roomID }?.name ?? "Без комнаты"
        assign.configuration?.title = cache == nil ? "Комната" : assigned
        choose.configuration?.title = cache?.name ?? "Список тайников"
        place.configuration?.title = placing ? "Поставить" : "Переместить"

        guard !failed else { return }
        guard let frame = frame else {
            activeRoom = nil
            candidateRoom = nil
            state.text = restoring ? "Восстанавливаю привязку…" : "Определяю положение телефона…"
            return
        }
        let cacheIDs = Set(caches.map(\.anchorID))
        if restoring {
            guard cacheIDs.isSubset(of: Set(frame.anchors.map(\.identifier))) else {
                state.text = "Восстанавливаю привязку…"
                return
            }
            restoring = false
            hint.text = "Привязка восстановлена."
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
            state.text = "Тайники \(caches.count) · Комнаты \(rooms.count)"
        } else {
            state.text = roomName ?? (rooms.isEmpty ? "Уровень ещё пуст" : "Вне отмеченной комнаты")
        }

        let path = UIBezierPath()
        if !editorVisible { updateCollection(frame) }
        for item in caches where editorVisible || (current != nil && item.roomID == current && collector.stage(item.id) == .hidden) {
            if editorVisible && placing && item.id == selectedID && !editingRooms { continue }
            guard let anchor = frame.anchors.first(where: { $0.identifier == item.anchorID }),
                  let rect = rectangle(anchor.transform, dimensions: item.size, frame: frame) else { continue }
            path.append(UIBezierPath(rect: rect))
        }
        outline.path = path.cgPath
        if editingRooms {
            let contour = drawingRoom ? draft : selectedRoom.flatMap { room in
                (room.floorY ?? floorHeight).map { y in room.polygon.map { SIMD3($0.x, y, $0.z) } }
            } ?? []
            preview.path = contourPath(contour, frame: frame)?.cgPath
        } else if editorVisible && placing,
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
        CGPoint(x: CGFloat(1 + p.x / p.w) * camera.bounds.width / 2,
                y: CGFloat(1 - p.y / p.w) * camera.bounds.height / 2)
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
        referenceImages = Set(hunt.photos.compactMap { $0.imageAnchor() })
        figureFinder.configure(hunt.photos)
    }
    private func applyReferences() {
        rebuildReferences()
        guard let config = camera.session.configuration as? ARWorldTrackingConfiguration else { return }
        config.initialWorldMap = nil
        config.detectionImages = referenceImages
        config.maximumNumberOfTrackedImages = 4
        camera.session.run(config)
    }
    private func numbers(_ title:String, message:String, fields:[(String,Int)], action:@escaping ([Int])->Void) {
        let alert = UIAlertController(title:title,message:message,preferredStyle:.alert)
        for (label,value) in fields {
            alert.addTextField { field in
                field.placeholder = label
                field.accessibilityLabel = label
                field.keyboardType = .numberPad
                field.text = String(value)
                field.clearButtonMode = .whileEditing
            }
        }
        alert.addAction(UIAlertAction(title:"Отмена",style:.cancel))
        alert.addAction(UIAlertAction(title:"Готово",style:.default) { _ in
            let values = (alert.textFields ?? []).compactMap { Int($0.text ?? "") }
            guard values.count == fields.count, values.allSatisfy({ (1...999999).contains($0) }) else {
                self.hint.text = "Введите положительные целые числа."; return
            }
            action(values)
        })
        present(alert,animated:true)
    }

    @objc private func giftOptions() {
        let menu = sheet("Выберите подарок",source:giftMenu)
        for cache in caches {
            menu.addAction(UIAlertAction(title:"\(cache.name) · $\(cache.price ?? 0)",style:.default) { _ in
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
        menu.addAction(UIAlertAction(title:"Задать цену",style:.default) { _ in
            self.numbers("Цена подарка",message:"Ценность в долларах",fields:[("Цена",cache.price ?? 240)]) { v in
                guard let i = self.caches.firstIndex(where:{ $0.id == cache.id }) else { return }
                self.caches[i].price = v[0]; self.markChanged()
            }
        })
        for (kind,title) in [("figure","Снять фигурку с этого ракурса"),("flat","Снять плоскую грань")] {
            menu.addAction(UIAlertAction(title:title,style:.default) { _ in
                self.photoWidth(id,kind:kind,initial:max(1,Int(cache.size.x*100)))
            })
        }
        if hunt.photos.contains(where:{ $0.owner == id }) {
            menu.addAction(UIAlertAction(title:"Очистить образцы",style:.destructive) { _ in self.removeSamples(id) })
        }
        present(menu,animated:true)
    }
    private func removeSamples(_ owner:String) {
        let a = UIAlertController(title:"Очистить образцы?",message:"Можно будет снять заново.",preferredStyle:.alert)
        a.addAction(UIAlertAction(title:"Отмена",style:.cancel))
        a.addAction(UIAlertAction(title:"Очистить",style:.destructive) { _ in
            self.hunt.photos.removeAll { $0.owner == owner }; self.applyReferences(); self.markChanged()
        })
        present(a,animated:true)
    }
    @objc private func cartOptions() {
        let menu = sheet("Подвижная тележка",source:cartMenu)
        let size = hunt.cart
        menu.message = "Размеры внутри: \(Int(round(size.x*100))) × \(Int(round(size.y*100))) × \(Int(round(size.z*100))) см. Снимайте разные рисунки по центру наружных стенок."
        menu.addAction(UIAlertAction(title:"Размеры коробки",style:.default) { _ in
            self.numbers("Размеры внутри, см",message:"Сверху вниз: ширина, высота, глубина.",fields:[
                ("Ширина",Int(round(size.x*100))),("Высота",Int(round(size.y*100))),("Глубина",Int(round(size.z*100)))]) { v in
                guard v.allSatisfy({ $0 <= 300 }) else { self.hint.text = "Размер коробки — до 300 см."; return }
                self.hunt.cart = SIMD3(Float(v[0]),Float(v[1]),Float(v[2])) / 100
                self.markChanged()
            }
        })
        for (kind,title) in [("front","Снять переднюю или заднюю стенку"),("side","Снять левую или правую стенку")] {
            menu.addAction(UIAlertAction(title:title,style:.default) { _ in self.photoWidth("cart",kind:kind,initial:8) })
        }
        if hunt.photos.contains(where:{ $0.owner == "cart" }) {
            menu.addAction(UIAlertAction(title:"Очистить фото тележки",style:.destructive) { _ in self.removeSamples("cart") })
        }
        menu.addAction(UIAlertAction(title:"Начать игру заново",style:.destructive) { _ in
            let a = UIAlertController(title:"Сбросить сбор подарков?",message:"Комнаты, тайники и фото сохранятся.",preferredStyle:.alert)
            a.addAction(UIAlertAction(title:"Отмена",style:.cancel))
            a.addAction(UIAlertAction(title:"Сбросить счёт",style:.destructive) { _ in self.collector.reset() })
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
        guard let plan = capture, let frame = trackedFrame(), let orientation = view.window?.windowScene?.interfaceOrientation else { return }
        let size = camera.bounds.size
        let box = captureGuide.frame
        let unit = CGRect(x:box.minX/size.width,y:box.minY/size.height,width:box.width/size.width,height:box.height/size.height)
        let sensor = unit.applying(frame.displayTransform(for:orientation,viewportSize:size).inverted()).standardized
        let img = CIImage(cvPixelBuffer:frame.capturedImage)
        let extent = img.extent
        let rect = CGRect(x:sensor.minX*extent.width,y:(1-sensor.maxY)*extent.height,width:sensor.width*extent.width,height:sensor.height*extent.height)
        guard let cg = imageContext.createCGImage(img,from:rect), let data = UIImage(cgImage:cg).jpegData(compressionQuality:0.88) else { return }
        let photo = HuntPhoto(owner:plan.owner,width:plan.width,jpeg:data,kind:plan.kind)
        endCapture()
        func accept() {
            hunt.photos.append(photo); applyReferences(); markChanged(); hint.text = "Ракурс добавлен. Сохраните уровень."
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
            label.font = .monospacedDigitSystemFont(ofSize:18,weight:.bold)
            label.textColor = .systemYellow
            label.backgroundColor = UIColor.black.withAlphaComponent(0.82)
            label.layer.cornerRadius = 5; label.clipsToBounds = true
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
        var seeds: [String:CGRect] = [:]
        let inverse = frame.camera.transform.inverse
        let k = frame.camera.intrinsics
        for item in caches where collector.stage(item.id) == .hidden {
            guard let home = homes[item.anchorID], hunt.photos.contains(where:{ $0.kind == "figure" && $0.owner == item.id.uuidString }) else { continue }
            let p = inverse * SIMD4(home,1)
            guard p.z < -0.05 else { continue }
            let span = CGFloat(max(item.size.x,item.size.y)*k.columns.0.x / -p.z)
            let x = CGFloat(k.columns.2.x + p.x*k.columns.0.x / -p.z)
            let y = CGFloat(k.columns.2.y - p.y*k.columns.1.y / -p.z)
            seeds[item.id.uuidString] = CGRect(x:x-span/2,y:y-span/2,width:span,height:span)
        }
        figureFinder.search(frame,seeds:seeds)
        for (key,pose) in figureFinder.poses where poses[key] == nil && frame.timestamp-pose.time < 0.30 {
            poses[key] = pose
        }
        var total = 0, delivered = 0
        for cache in caches {
            let value = cache.price ?? 0
            total += value
            let id = cache.id.uuidString
            let pose = poses[id]
            collector.observe(cache.id,pose:pose,home:homes[cache.anchorID],
                              threshold:max(0.12,simd_length(cache.size)*0.6),cart:cart)
            switch collector.stage(cache.id) {
            case .delivered: delivered += value
            case .carried:
                if let p = pose?.position {
                    badge(id,text:"$\(value)",at:p + SIMD3(0,cache.size.y/2+0.025,0),projection:projection)
                }
            case .hidden: break
            }
        }
        if let cart = cart {
            badge("cart",text:"\(delivered)/\(total)",at:cart.center + SIMD3(0,cart.size.y/2+0.045,0),projection:projection)
        }
    }
}
