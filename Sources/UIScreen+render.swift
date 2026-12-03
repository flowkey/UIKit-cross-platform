//
//  UIScreen+render.swift
//  UIKit
//
//  Created by Chris on 08.08.17.
//  Copyright © 2017 flowkey. All rights reserved.
//

extension UIScreen {
    @MainActor
    func render(window: UIWindow?, atTime frameTimer: Timer) {
        guard let window = window else {
            print("Not rendering because `window` was `nil`")
            return
        }

        for displayLink in DisplayLink.activeDisplayLinks where !displayLink.isPaused {
            displayLink.callback?()
        }
        UIView.animateIfNeeded(at: frameTimer)
        window.sdlDrawAndLayoutTreeIfNeeded()

        // When nothing changed, the screen keeps showing the last frame.
        guard CALayer.layerTreeIsDirty, let renderer, renderer.beginFrame(pointSize: bounds.size) else {
            return
        }

        // Rendering can make the tree dirty again, so the flag is reset first.
        // It is set again when the frame can't be shown.
        CALayer.layerTreeIsDirty = false
        renderer.clippingRect = window.bounds
        window.layer.render(with: renderer)
        if !renderer.endFrame() {
            CALayer.layerTreeIsDirty = true
        }
    }
}
