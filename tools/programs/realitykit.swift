// Copyright 2026 Alex Garcia
// SPDX-License-Identifier: Apache-2.0

// A box with a lit or an unlit material, drawn by RealityKit's renderer into a picture. See tools/programs.sh.

import Foundation
import Metal
import RealityKit

@_silgen_name("pretendDevice") func pretendDevice() -> Unmanaged<AnyObject>

@MainActor func draw() throws {
    let device = pretendDevice().takeUnretainedValue() as! MTLDevice
    let lit = !CommandLine.arguments.contains("unlit")
    let renderer = try RealityRenderer()
    let material: any Material = lit ? SimpleMaterial(color: .red, isMetallic: false) : UnlitMaterial(color: .red)
    renderer.entities.append(ModelEntity(mesh: .generateBox(size: 0.5), materials: [material]))
    let light = DirectionalLight()
    light.light.intensity = 3000
    renderer.entities.append(light)
    let camera = PerspectiveCamera()
    camera.position = [0, 0, 2]
    renderer.entities.append(camera)
    renderer.activeCamera = camera
    let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: 128, height: 128, mipmapped: false)
    d.usage = [.renderTarget, .shaderRead]
    guard let picture = device.makeTexture(descriptor: d) else { throw CocoaError(.featureUnsupported) }
    let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: picture))
    // the first frames are without the box: its mesh and its functions come later
    var frames = 0, longest = 0.0
    for _ in 0..<20 {
        var done = false
        try renderer.updateAndRender(deltaTime: 0.1, cameraOutput: output, onComplete: { _ in done = true })
        let began = Date(), until = began.addingTimeInterval(60)
        while !done && Date() < until {
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        }
        frames += done ? 1 : 0
        longest = max(longest, Date().timeIntervalSince(began))
    }
    // (the first one waits for its programs: 0.3 s alone, 2.3 s beside seven others of this, and once more than the 5 s that it had here)
    print("the longest frame: \(longest) s")
    print(frames == 20 ? "through" : "wrong \(20 - frames) of 20 frames have no end")
}

do {
    try MainActor.assumeIsolated { try draw() }
} catch {
    print("wrong \(error)")
}
