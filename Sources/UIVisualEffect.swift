//
//  UIVisualEffect.swift
//  UIKit
//
//  Created by Chris on 24.07.17.
//  Copyright © 2017 flowkey. All rights reserved.
//

@MainActor
public class UIVisualEffect {}

public class UIBlurEffect: UIVisualEffect {
    public let style: UIBlurEffectStyle

    public init(style: UIBlurEffectStyle) {
        self.style = style
    }
}

public enum UIBlurEffectStyle: Sendable {
    case extraLight
    case light
    case dark
}
