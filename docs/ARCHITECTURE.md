# Architecture

*WORK IN PROGRESS*

## Overview
![overall-architecture](https://user-images.githubusercontent.com/10008938/42947401-84bbd778-8b6d-11e8-992b-d0625b1fe1e9.png)

UIKit-cross-platform is based on the following APIs for rendering and accessing other device functionatlities:
- [GPUCore](https://github.com/flowkey/GPUCore) for graphics rendering, with [Metal](https://developer.apple.com/metal/) on a Mac and [Vulkan](https://www.vulkan.org/) on Android
- [SDL2](https://www.libsdl.org/) for additional device functionalities
- [SDL_ttf](https://www.libsdl.org/projects/SDL_ttf/) for fonts rendering

Swift code is compiled:
- with [Swift Package Manager](https://github.com/apple/swift-package-manager) for Android
- with [Xcode](https://developer.apple.com/xcode/) for Mac

On Android the compiled Swift Code is called through the [JNI (Java Native Interface)](https://docs.oracle.com/javase/7/docs/technotes/guides/jni/spec/jniTOC.html) similar to C/C++ Code with the [NDK](https://developer.android.com/ndk/).

## Rendering

Each frame, `UIScreen` renders the window's layer tree into a `GPURenderer`, which records vertices, batches (by texture, mask, sampler and clip) and offscreen passes for group opacity, rounded-corner clipping and masks. Quads that a later opaque rectangle covers are dropped before `GPUFrameEncoder` draws the frame with the layer shader through GPUCore's device: `MetalDevice` on a Mac, `VulkanDevice` on Android. On Android the screen is drawn in the display's rotation, so the compositor shows frames as they are.