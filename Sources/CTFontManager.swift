//
//  CTFontManager.swift
//  UIKit
//

#if os(Android)
/// A resource's path inside the app's assets, as Android has no Foundation `URL`.
public typealias CFURL = String
#else
import Foundation
#endif

public enum CTFontManagerScope: Sendable {
    case none, process, persistent, session
}

/// Makes the font file at `fontURL` available to `UIFont(name:size:)` and `UIFontDescriptor`, as Core Text does.
@MainActor
@discardableResult
public func CTFontManagerRegisterFontsForURL(_ fontURL: CFURL, _ scope: CTFontManagerScope, _ error: UnsafeMutableRawPointer?) -> Bool {
    #if os(Android)
    let path = fontURL
    #else
    let path = (fontURL as URL).path
    #endif
    return (try? UIFont.loadFont(fromPath: path)) != nil
}
