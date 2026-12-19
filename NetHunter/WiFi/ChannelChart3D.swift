import SceneKit
import SwiftUI

/// The channel chart in 3D: each network gets its own row in depth, so overlapping networks no longer hide each other.
/// Drag to turn it, scroll or pinch to zoom.
struct ChannelChart3D: NSViewRepresentable {
    let networks: [NearbyNetwork]
    let band: WiFiBand

    final class Coordinator {
        var key = ""
        var placedRows = -1
        let content = SCNNode()
        let camera = SCNNode()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> SCNView {
        let view = SCNView()
        view.backgroundColor = .clear
        view.allowsCameraControl = true
        view.antialiasingMode = .multisampling4X
        let scene = SCNScene()
        scene.rootNode.addChildNode(context.coordinator.content)

        let ambient = SCNNode()
        ambient.light = SCNLight()
        ambient.light?.type = .ambient
        ambient.light?.intensity = 500
        scene.rootNode.addChildNode(ambient)
        let sun = SCNNode()
        sun.light = SCNLight()
        sun.light?.type = .directional
        sun.light?.intensity = 800
        sun.eulerAngles = SCNVector3(-0.9, 0.4, 0)
        scene.rootNode.addChildNode(sun)

        let camera = context.coordinator.camera
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 40
        scene.rootNode.addChildNode(camera)
        view.scene = scene
        view.pointOfView = camera
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        let key = band.rawValue + networks.map { "\($0.id)\($0.rssi)\($0.channel)\($0.widthMHz)\($0.isCurrent)" }.joined()
        guard key != context.coordinator.key else { return }
        let bandChanged = !context.coordinator.key.hasPrefix(band.rawValue)
        context.coordinator.key = key
        build(into: context.coordinator.content)
        // Keep the angle the user turned it to; fit again only for a new band or the first real data.
        let c = context.coordinator
        if bandChanged || (c.placedRows <= 0 && !networks.isEmpty) {
            view.pointOfView = c.camera
            let size = view.bounds.size
            let aspect = size.width > 10 && size.height > 10 ? Double(size.width / size.height) : 2.5
            placeCamera(c.camera, aspect: aspect)
            c.placedRows = networks.count
        }
    }

    // MARK: - Scene

    private var range: ClosedRange<Double> {
        switch band {
        case .ghz24: -1...16
        case .ghz5: 30...180
        case .ghz6: -3...237
        case .unknown: 0...1
        }
    }

    private var ticks: [Int] {
        switch band {
        case .ghz24: Array(1...14)
        case .ghz5: [36, 44, 52, 60, 100, 108, 116, 124, 132, 140, 149, 157, 165, 173]
        case .ghz6: Array(stride(from: 1, through: 233, by: 32))
        case .unknown: []
        }
    }

    private let width = 24.0      // scene units for the whole channel range
    private let height = 6.0      // -100 dBm … -20 dBm
    /// Rows get thinner when there are many, so the whole chart keeps the same depth.
    private var rowDepth: Double { min(1.1, 12 / Double(max(networks.count, 1))) }
    private var totalDepth: Double { Double(max(networks.count, 1)) * rowDepth }

    private func x(_ channel: Double) -> Double {
        (channel - range.lowerBound) / (range.upperBound - range.lowerBound) * width - width / 2
    }

    private func y(_ rssi: Int) -> Double {
        max(0.05, (Double(rssi) + 100) / 80 * height)
    }

    private func placeCamera(_ camera: SCNNode, aspect: Double) {
        let depth = totalDepth
        let ty = height * 0.42, tz = -depth / 2 + rowDepth / 2
        let target = SCNVector3(0, ty, tz)
        let vfov = 40.0 * .pi / 180
        let hfov = 2 * atan(tan(vfov / 2) * aspect)
        let halfWidth = width / 2 + 2.2           // the channel range plus the dBm labels
        let halfHeight = height / 2 + depth * 0.12 + 0.6
        let distance = max(halfWidth / tan(hfov / 2), halfHeight / tan(vfov / 2)) + depth / 2
        let elevation = 18.0 * .pi / 180
        camera.position = SCNVector3(0, ty + distance * sin(elevation), tz + distance * cos(elevation))
        camera.look(at: target)
    }

    private func build(into root: SCNNode) {
        root.childNodes.forEach { $0.removeFromParentNode() }
        // Strongest at the back, so weaker ones in front stay visible.
        let rows = networks.sorted { $0.rssi > $1.rssi }
        let depth = totalDepth
        let rowDepth = self.rowDepth
        // Name only the connected network and the strongest few visible ones, so labels don't pile up.
        let labelled = Set(rows.filter { !$0.isHidden && $0.rssi >= -82 }.prefix(8).map(\.id))
            .union(rows.filter(\.isCurrent).map(\.id))

        // floor and channel ticks
        let floor = SCNBox(width: width + 1, height: 0.02, length: depth + 1, chamferRadius: 0)
        floor.firstMaterial?.diffuse.contents = NSColor.secondaryLabelColor.withAlphaComponent(0.08)
        let floorNode = SCNNode(geometry: floor)
        floorNode.position = SCNVector3(0, -0.01, -depth / 2 + rowDepth / 2)
        root.addChildNode(floorNode)
        for ch in ticks {
            let line = SCNBox(width: 0.03, height: 0.01, length: depth + 1, chamferRadius: 0)
            line.firstMaterial?.diffuse.contents = NSColor.secondaryLabelColor.withAlphaComponent(0.35)
            let node = SCNNode(geometry: line)
            node.position = SCNVector3(x(Double(ch)), 0.005, -depth / 2 + rowDepth / 2)
            root.addChildNode(node)
            root.addChildNode(label("\(ch)", size: 0.6, color: .secondaryLabelColor,
                                    at: SCNVector3(x(Double(ch)), 0.05, rowDepth / 2 + 0.9)))
        }
        // dBm scale on the left
        for dbm in stride(from: -90, through: -30, by: 20) {
            let line = SCNBox(width: width + 1, height: 0.01, length: 0.02, chamferRadius: 0)
            line.firstMaterial?.diffuse.contents = NSColor.secondaryLabelColor.withAlphaComponent(0.25)
            let node = SCNNode(geometry: line)
            node.position = SCNVector3(0, y(dbm), -depth + rowDepth / 2 - 0.5)
            root.addChildNode(node)
            root.addChildNode(label("\(dbm) dBm", size: 0.5, color: .secondaryLabelColor,
                                    at: SCNVector3(-width / 2 - 2.6, y(dbm), -depth + rowDepth / 2 - 0.5)))
        }

        // Name labels already placed (centre x, y, half width), to lift a new one above any it would cover.
        var placed: [(x: Double, y: Double, half: Double)] = []
        for (i, n) in rows.enumerated() {
            let z = -Double(rows.count - 1 - i) * rowDepth
            let half = Double(n.widthMHz) / 5 / 2
            let x0 = x(n.center - half), x1 = x(n.center + half)
            let top = y(n.rssi)
            let slope = (x1 - x0) * 0.12
            let path = NSBezierPath()
            path.move(to: NSPoint(x: x0, y: 0))
            path.curve(to: NSPoint(x: x0 + slope * 2, y: top),
                       controlPoint1: NSPoint(x: x0 + slope, y: 0),
                       controlPoint2: NSPoint(x: x0 + slope, y: top))
            path.line(to: NSPoint(x: x1 - slope * 2, y: top))
            path.curve(to: NSPoint(x: x1, y: 0),
                       controlPoint1: NSPoint(x: x1 - slope, y: top),
                       controlPoint2: NSPoint(x: x1 - slope, y: 0))
            path.close()
            path.flatness = 0.05
            let shape = SCNShape(path: path, extrusionDepth: rowDepth * 0.65)
            let color = n.isHidden ? NSColor.systemGray : NSColor(n.isCurrent ? Color.blue : ChannelChart.color(for: n.displayName))
            let material = SCNMaterial()
            material.diffuse.contents = color.withAlphaComponent(n.isCurrent ? 0.95 : 0.8)
            material.lightingModel = .physicallyBased
            material.roughness.contents = 0.5
            shape.materials = [material]
            let node = SCNNode(geometry: shape)
            node.position = SCNVector3(0, 0, z)
            root.addChildNode(node)

            if labelled.contains(n.id) {
                let name = n.displayName + (n.isCurrent ? "（接続中）" : "")
                let text = "\(name) \(n.rssi)"
                let size = n.isCurrent ? 0.75 : 0.6
                let cx = (x0 + x1) / 2
                let half = Double(text.count) * size * 0.55 / 2
                var ly = top + 0.5
                while placed.contains(where: { abs($0.x - cx) < $0.half + half && abs($0.y - ly) < size * 1.2 }) {
                    ly += size * 1.3
                }
                placed.append((cx, ly, half))
                root.addChildNode(label(text, size: size, color: color, at: SCNVector3(cx, ly, z + rowDepth * 0.3)))
            }
        }
    }

    private func label(_ text: String, size: Double, color: NSColor, at position: SCNVector3) -> SCNNode {
        let geometry = SCNText(string: text, extrusionDepth: 0)
        geometry.font = NSFont.systemFont(ofSize: 10, weight: .semibold)
        geometry.flatness = 0.2
        geometry.firstMaterial?.diffuse.contents = color
        geometry.firstMaterial?.lightingModel = .constant
        geometry.firstMaterial?.isDoubleSided = true
        let node = SCNNode(geometry: geometry)
        let scale = size / 10
        node.scale = SCNVector3(scale, scale, scale)
        // centre the text on its position
        let (minB, maxB) = node.boundingBox
        node.pivot = SCNMatrix4MakeTranslation((minB.x + maxB.x) / 2, minB.y, 0)
        let holder = SCNNode()
        holder.position = position
        holder.constraints = [SCNBillboardConstraint()]
        holder.addChildNode(node)
        return holder
    }
}
