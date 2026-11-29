import AppKit
import SceneKit
import Testing

@testable import DShift

@MainActor
struct ModelToolTests {
    private func makeWindow() -> ModelWindow {
        _ = NSApplication.shared
        return ModelWindow(cascade: 0, present: false)
    }

    @Test func latheGeometryHasExpectedCountsAndFiniteVertices() {
        let profile = (0..<12).map { index in
            let t = CGFloat(index) / 11
            return CGPoint(x: 0.4 + sin(t * .pi) * 0.6, y: t * 2 - 1)
        }
        let segments = 36
        let geometry = Mesh.lathe(profile, segments: segments)

        let vertexSource = geometry.sources(for: .vertex).first
        let normalSource = geometry.sources(for: .normal).first
        let element = geometry.elements.first

        let expectedVertices = profile.count * (segments + 1)
        let expectedTriangles = (profile.count - 1) * segments * 2

        #expect(vertexSource?.vectorCount == expectedVertices)
        #expect(normalSource?.vectorCount == expectedVertices)
        #expect(element?.primitiveType == .triangles)
        #expect(element?.primitiveCount == expectedTriangles)

        let (minBound, maxBound) = geometry.boundingBox
        #expect(minBound.x.isFinite && maxBound.x.isFinite)
        #expect(minBound.y.isFinite && maxBound.y.isFinite)
        #expect(minBound.z.isFinite && maxBound.z.isFinite)
        #expect(maxBound.x > 0.9 && minBound.x < -0.9)
        #expect(maxBound.y > 0.9 && minBound.y < -0.9)
    }

    @Test func tubeGeometryHasExpectedCountsAndFiniteVertices() {
        let points = (0..<10).map { index in
            let t = CGFloat(index) * 0.4
            return SCNVector3(cos(t), CGFloat(index) * 0.3, sin(t))
        }
        let radii = (0..<10).map { index in
            CGFloat(0.15 - Double(index) * 0.01)
        }
        let sides = 24
        let samplesPerSegment = 8
        let geometry = Mesh.tube(through: points, radii: radii, sides: sides, samplesPerSegment: samplesPerSegment)

        let vertexSource = geometry.sources(for: .vertex).first
        let normalSource = geometry.sources(for: .normal).first
        let element = geometry.elements.first

        let expectedRings = (points.count - 1) * samplesPerSegment + 1
        let expectedVertices = expectedRings * (sides + 1)
        let expectedTriangles = (expectedRings - 1) * sides * 2

        #expect(vertexSource?.vectorCount == expectedVertices)
        #expect(normalSource?.vectorCount == expectedVertices)
        #expect(element?.primitiveType == .triangles)
        #expect(element?.primitiveCount == expectedTriangles)

        let (minBound, maxBound) = geometry.boundingBox
        #expect(minBound.x.isFinite && maxBound.x.isFinite)
        #expect(minBound.y.isFinite && maxBound.y.isFinite)
        #expect(minBound.z.isFinite && maxBound.z.isFinite)
        #expect(maxBound.y > minBound.y)
    }

    @Test func namedMaterialsAreSharedAndOverridesAllocateDistinctMaterials() {
        let window = makeWindow()
        defer { window.close() }

        window.add([
            "mat": "pearl",
            "color": "#f0ece6",
            "metalness": 0.1,
            "roughness": 0.35,
        ])

        #expect(
            window.add([
                "shape": "sphere",
                "position": [0.0, 0.0, 0.0],
                "radius": 0.5,
                "m": "pearl",
            ]))
        #expect(
            window.add([
                "shape": "box",
                "position": [2.0, 0.0, 0.0],
                "size": [1.0, 1.0, 1.0],
                "m": "pearl",
            ]))
        #expect(
            window.add([
                "shape": "sphere",
                "position": [4.0, 0.0, 0.0],
                "radius": 0.5,
                "m": "pearl",
                "color": "#ff0000",
            ]))
        #expect(
            window.add([
                "shape": "sphere",
                "position": [6.0, 0.0, 0.0],
                "radius": 0.5,
                "m": "pearl",
                "opacity": 0.3,
            ]))

        let children = window.model.childNodes
        #expect(children.count == 4)

        let firstMaterial = children[0].geometry?.firstMaterial
        let secondMaterial = children[1].geometry?.firstMaterial
        let colorOverrideMaterial = children[2].geometry?.firstMaterial
        let opacityOverrideMaterial = children[3].geometry?.firstMaterial

        #expect(firstMaterial != nil)
        #expect(firstMaterial === secondMaterial)
        #expect(colorOverrideMaterial != nil)
        #expect(colorOverrideMaterial !== firstMaterial)
        #expect(opacityOverrideMaterial != nil)
        #expect(opacityOverrideMaterial !== firstMaterial)

        let overriddenColor = (colorOverrideMaterial?.diffuse.contents as? NSColor)?.usingColorSpace(.sRGB)
        #expect(overriddenColor != nil)
        #expect(abs((overriddenColor?.redComponent ?? 0) - 1.0) < 0.01)
        #expect(abs((overriddenColor?.greenComponent ?? 1) - 0.0) < 0.01)
        #expect(abs((overriddenColor?.blueComponent ?? 1) - 0.0) < 0.01)

        #expect(opacityOverrideMaterial?.blendMode == .alpha)
        #expect(opacityOverrideMaterial?.writesToDepthBuffer == false)
        #expect(opacityOverrideMaterial?.isDoubleSided == true)
    }

    @Test func framingIsCoalescedDuringBulkAddAndExactAfterFinish() {
        let window = makeWindow()
        defer { window.close() }

        window.add([
            "mat": "steel",
            "color": "#a0a8b0",
            "metalness": 0.85,
            "roughness": 0.25,
        ])

        for index in 0..<500 {
            let x = Double(index % 25) * 0.4 - 4.8
            let y = Double(index / 25) * 0.4 - 3.8
            window.add([
                "shape": "box",
                "position": [x, y, 0.0],
                "size": [0.2, 0.2, 0.2],
                "m": "steel",
            ])
        }

        window.finishFraming()

        #expect(window.frameCount < 500)
        #expect(window.frameCount >= 1)

        let (center, radius) = window.model.boundingSphere
        let expectedDistance = max(CGFloat(radius), 0.5) / sin(CGFloat(35) * .pi / 360) * 1.1
        #expect(abs(window.framedDistance - expectedDistance) < 0.001)
        #expect(abs(window.model.pivot.m41 - center.x) < 0.001)
        #expect(abs(window.model.pivot.m42 - center.y) < 0.001)
        #expect(abs(window.model.pivot.m43 - center.z) < 0.001)
    }

    @Test func benchmarkMeshGenerationAndStreaming500Parts() {
        let clock = ContinuousClock()

        let latheProfile = (0..<30).map { index in
            let t = CGFloat(index) / 29
            return CGPoint(x: 0.3 + sin(t * .pi) * 0.7, y: t * 4 - 2)
        }
        let tubePoints = (0..<50).map { index in
            let t = CGFloat(index) * 0.25
            return SCNVector3(cos(t) * 2, CGFloat(index) * 0.1 - 2.5, sin(t) * 2)
        }
        let tubeRadii = Array(repeating: CGFloat(0.08), count: 50)

        let meshElapsed = clock.measure {
            for _ in 0..<100 {
                _ = Mesh.lathe(latheProfile, segments: 72)
            }
            for _ in 0..<50 {
                _ = Mesh.tube(through: tubePoints, radii: tubeRadii)
            }
        }

        let window = makeWindow()
        defer { window.close() }
        window.add([
            "mat": "hull",
            "color": "#cfd6df",
            "metalness": 0.7,
            "roughness": 0.3,
        ])

        let parts: [JSON] = (0..<500).map { index in
            let x = Double(index % 25) * 0.35 - 4.2
            let y = Double(index / 25) * 0.35 - 3.5
            return [
                "shape": "box",
                "position": [x, y, Double(index % 5) * 0.2],
                "size": [0.25, 0.25, 0.25],
                "m": "hull",
            ]
        }

        let streamElapsed = clock.measure {
            for part in parts {
                window.add(part)
            }
            window.finishFraming()
        }

        let meshMs =
            Double(meshElapsed.components.seconds) * 1000
            + Double(meshElapsed.components.attoseconds) / 1e15
        let streamMs =
            Double(streamElapsed.components.seconds) * 1000
            + Double(streamElapsed.components.attoseconds) / 1e15
        print(
            String(
                format: "BENCHMARK mesh(100x lathe + 50x tube): %.2f ms | stream(500 parts): %.2f ms (frames=%d)",
                meshMs, streamMs, window.frameCount))
    }
}
