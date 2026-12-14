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

final class HuntController: UIViewController, ARSessionDelegate {
    private let camera = ARSCNView()
    private let outline = CAShapeLayer()
    private let crosshair = UILabel()
    private let state = UILabel()
    private let hint = UILabel()
    private let place = UIButton(type: .system)
    private let save = UIButton(type: .system)
    private let restart = UIButton(type: .system)
    private let anchorName = "christmas-cache"
    private var anchorID: UUID?
    private var restoring = false
    private var busy = false
    private var failed = false
    private var epoch = 0
    private var clock: CADisplayLink?
    private var mapFile: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("apartment.worldmap")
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
        outline.fillColor = UIColor.clear.cgColor
        outline.strokeColor = UIColor.systemYellow.cgColor
        outline.lineWidth = 3
        camera.layer.addSublayer(outline)

        crosshair.text = "+"
        crosshair.font = .monospacedSystemFont(ofSize: 24, weight: .medium)
        crosshair.textColor = .white
        crosshair.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(crosshair)
        NSLayoutConstraint.activate([
            crosshair.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            crosshair.centerYAnchor.constraint(equalTo: view.centerYAnchor)
        ])

        for label in [state, hint] {
            label.font = .preferredFont(forTextStyle: .subheadline)
            label.textColor = .white
            label.numberOfLines = 0
            label.backgroundColor = UIColor.black.withAlphaComponent(0.7)
            label.layer.cornerRadius = 4
            label.clipsToBounds = true
        }
        let labels = UIStackView(arrangedSubviews: [state, hint])
        labels.axis = .vertical
        labels.spacing = 4
        let buttons = UIStackView(arrangedSubviews: [place, save, restart])
        buttons.spacing = 8
        for (button, title, action) in [
            (place, "Поставить рамку", #selector(placeAnchor)),
            (save, "Сохранить карту", #selector(saveMap)),
            (restart, "Новый тест", #selector(confirmRestart))
        ] {
            button.configuration = .filled()
            button.setTitle(title, for: .normal)
            button.addTarget(self, action: action, for: .touchUpInside)
        }
        for stack in [labels, buttons] {
            stack.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(stack)
        }
        let area = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            labels.topAnchor.constraint(equalTo: area.topAnchor, constant: 8),
            labels.leadingAnchor.constraint(equalTo: area.leadingAnchor, constant: 10),
            labels.trailingAnchor.constraint(lessThanOrEqualTo: area.trailingAnchor, constant: -10),
            buttons.trailingAnchor.constraint(equalTo: area.trailingAnchor, constant: -10),
            buttons.bottomAnchor.constraint(equalTo: area.bottomAnchor, constant: -8)
        ])
        loadSession()
        let link = CADisplayLink(target: self, selector: #selector(refresh))
        link.preferredFramesPerSecond = 30
        link.add(to: .main, forMode: .common)
        clock = link
    }

    private func loadSession() {
        guard ARWorldTrackingConfiguration.isSupported else {
            failed = true
            state.text = "Устройство не поддерживает пространственный трекинг."
            return
        }
        let configuration = ARWorldTrackingConfiguration()
        configuration.worldAlignment = .gravity
        if FileManager.default.fileExists(atPath: mapFile.path) {
            do {
                let data = try Data(contentsOf: mapFile)
                guard let map = try NSKeyedUnarchiver.unarchivedObject(ofClass: ARWorldMap.self, from: data),
                      let anchor = map.anchors.first(where: { $0.name == anchorName }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                anchorID = anchor.identifier
                restoring = true
                configuration.initialWorldMap = map
                hint.text = "Вернитесь туда, где сохраняли карту. Медленно осмотрите комнату."
            } catch {
                failed = true
                state.text = "Ошибка чтения карты. Новый тест начнёт расстановку заново."
                return
            }
        } else {
            hint.text = "Держите телефон в полуметре от тайника. Наведите крест на его центр."
        }
        camera.session.run(configuration, options: [.resetTracking, .removeExistingAnchors])
    }

    private func trackedFrame() -> ARFrame? {
        guard !failed, let frame = camera.session.currentFrame,
              case .normal = frame.camera.trackingState else { return nil }
        return frame
    }

    @objc private func placeAnchor() {
        guard !restoring, !busy, let frame = trackedFrame() else { return }
        if let old = frame.anchors.first(where: { $0.identifier == anchorID }) {
            camera.session.remove(anchor: old)
        }
        var offset = matrix_identity_float4x4
        offset.columns.3.z = -0.5
        let point = (frame.camera.transform * offset).columns.3
        var transform = matrix_identity_float4x4
        transform.columns.3 = point
        let anchor = ARAnchor(name: anchorName, transform: transform)
        anchorID = anchor.identifier
        camera.session.add(anchor: anchor)
        hint.text = "Обойдите тайник, захватите камерой мебель рядом. Затем сохраните карту."
    }

    @objc private func saveMap() {
        guard let id = anchorID, !busy, !restoring,
              let frame = trackedFrame(), frame.worldMappingStatus == .mapped ||
                frame.worldMappingStatus == .extending else { return }
        busy = true
        let generation = epoch
        camera.session.getCurrentWorldMap { [weak self] map, error in
            DispatchQueue.main.async {
                guard let self = self, generation == self.epoch else { return }
                self.busy = false
                guard let map = map, map.anchors.contains(where: { $0.identifier == id }) else {
                    self.hint.text = error?.localizedDescription ?? "Карта ещё строится. Осмотрите комнату и повторите."
                    return
                }
                do {
                    map.anchors.removeAll { $0.name == self.anchorName && $0.identifier != id }
                    let data = try NSKeyedArchiver.archivedData(withRootObject: map, requiringSecureCoding: true)
                    try data.write(to: self.mapFile, options: [.atomic, .completeFileProtection])
                    self.hint.text = "Сохранено. Закройте приложение через переключатель и откройте снова."
                } catch {
                    self.hint.text = "Сохранение: " + error.localizedDescription
                }
            }
        }
    }

    @objc private func confirmRestart() {
        let alert = UIAlertController(title: "Начать новый тест?", message: "Сохранённая карта и тестовая рамка будут удалены.", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "Отмена", style: .cancel))
        alert.addAction(UIAlertAction(title: "Начать заново", style: .destructive) { _ in
            do {
                if FileManager.default.fileExists(atPath: self.mapFile.path) {
                    try FileManager.default.removeItem(at: self.mapFile)
                }
                self.epoch += 1
                self.restoring = false
                self.failed = false
                self.busy = false
                self.anchorID = nil
                self.loadSession()
            } catch { self.hint.text = error.localizedDescription }
        })
        present(alert, animated: true)
    }

    @objc private func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        outline.path = nil
        crosshair.isHidden = restoring || failed
        place.isHidden = restoring
        save.isHidden = restoring
        restart.isEnabled = !busy
        let frame = trackedFrame()
        place.isEnabled = frame != nil && !busy
        save.isEnabled = false
        guard !failed else { return }
        guard let frame = frame else {
            state.text = restoring ? "Ищу сохранённую комнату…" : "Определяю положение телефона…"
            return
        }
        guard let anchor = frame.anchors.first(where: { $0.identifier == anchorID }) else {
            state.text = restoring ? "Ищу сохранённый тайник…" : "Камера готова"
            return
        }
        if restoring {
            state.text = "Привязка восстановлена"
            hint.text = "Подойдите к тайнику с другой стороны и проверьте положение рамки."
        } else {
            let ready = frame.worldMappingStatus == .mapped || frame.worldMappingStatus == .extending
            state.text = busy ? "Сохраняю карту…" : (ready ? "Можно сохранять" : "Сканирую окружение…")
            save.isEnabled = ready && !busy
        }
        drawBox(anchor, frame: frame)
    }

    private func drawBox(_ anchor: ARAnchor, frame: ARFrame) {
        guard let orientation = view.window?.windowScene?.interfaceOrientation,
              orientation.isLandscape else { return }
        let size = camera.bounds.size
        let vp = frame.camera.projectionMatrix(for: orientation, viewportSize: size, zNear: 0.02, zFar: 50)
            * frame.camera.viewMatrix(for: orientation) * anchor.transform
        var vertices: [SIMD4<Float>] = []
        for i in 0..<8 {
            vertices.append(vp * SIMD4<Float>(
                i & 1 == 0 ? -0.12 : 0.12,
                i & 2 == 0 ? -0.08 : 0.08,
                i & 4 == 0 ? -0.08 : 0.08, 1))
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
        let points = clipped.filter { $0.w > 0 }.map { p in
            CGPoint(x: CGFloat(1 + p.x / p.w) * size.width / 2,
                    y: CGFloat(1 - p.y / p.w) * size.height / 2)
        }
        guard let left = points.map({ $0.x }).min(), let right = points.map({ $0.x }).max(),
              let top = points.map({ $0.y }).min(), let bottom = points.map({ $0.y }).max() else { return }
        let rect = CGRect(x: left, y: top, width: right-left, height: bottom-top).intersection(camera.bounds)
        if !rect.isEmpty { outline.path = UIBezierPath(rect: rect).cgPath }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        failed = true
        state.text = "Ошибка AR: " + error.localizedDescription
    }

    func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool { true }
}
