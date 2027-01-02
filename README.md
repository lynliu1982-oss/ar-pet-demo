# AR Pet Demo

Native SwiftUI + ARKit + RealityKit prototype for a golden retriever and a spaniel in a real scene. Use the 金毛/史宾格 switch at the top to change dogs.

- Launch on a physical ARKit-capable iPhone; allow camera access.
- Scan a horizontal surface, tap to place.
- Action buttons follow the selected dog. Golden: walk, run, jump, turn head, give paw, bark. Spaniel: walk, run, sit, eat, bark (shared bark audio). Walk/run also translate the character entity in the AR scene.
- No network or microphone is used. Model and skeletal animations are bundled assets.
- Reset button allows placement again.

## Build

Run `unzip -q Assets-part1.zip && unzip -q Assets-part2.zip && unzip -q Assets-part3.zip` then `xcodegen generate` in this directory, then open ARPetDemo.xcodeproj. Select your Apple Developer team for physical-device signing. Use a new App Store Connect app record for any TestFlight release.

## Asset provenance

Golden Retriever by Grab3D, CC0 1.0: https://grab3d.com/models/animals/golden-retriever/.
Source author discloses AI-assisted generation with Meshy and Blender cleanup. Rigged mesh has 46 joints; optimized to 66,000 triangles. Original idle, walk, run; custom jump, head-turn and paw actions added. All six USDZ files retain the full rig and included textures.
USD skeleton transforms and CPU-skinned mesh points were verified with OpenUSD; RealityKit on-device playback is pending verification.

The earlier Mesh2Motion 53-joint example was replaced with the more detailed golden retriever. No credentials belong in this public repository.

Spaniel: user-supplied rigged GLB (476,868 triangles, 46 joints, idle/walk/run/sit/eat clips),
decimated in Blender to 104,893 triangles total (85k body + 20k fur strands, matching the
golden's shipped 105,000-triangle tier), textures reduced to 1024, exported as
spaniel-{idle,walk,run,sit,eat}.usdz in Assets-part3.zip.
