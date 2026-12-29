# AR Pet Demo

Native SwiftUI + ARKit + RealityKit prototype for a golden retriever in a real scene.

- Launch on a physical ARKit-capable iPhone; allow camera access.
- Scan a horizontal surface, tap to place.
- Five action buttons: walk, run, jump, turn head, give paw. Walk/run also translate the character entity in the AR scene.
- No network or microphone is used. Model and skeletal animations are bundled assets.
- Reset button allows placement again.

## Build

Run `unzip -q Assets-part1.zip && unzip -q Assets-part2.zip` then `xcodegen generate` in this directory, then open ARPetDemo.xcodeproj. Select your Apple Developer team for physical-device signing. Use a new App Store Connect app record for any TestFlight release.

## Asset provenance

Golden Retriever by Grab3D, CC0 1.0: https://grab3d.com/models/animals/golden-retriever/.
Source author discloses AI-assisted generation with Meshy and Blender cleanup. Rigged mesh has 46 joints; optimized to 66,000 triangles. Original idle, walk, run; custom jump, head-turn and paw actions added. All six USDZ files retain the full rig and included textures.
USD skeleton transforms and CPU-skinned mesh points were verified with OpenUSD; RealityKit on-device playback is pending verification.

The earlier Mesh2Motion 53-joint example was replaced with the more detailed golden retriever. No credentials belong in this public repository.
