//
//  GlassModifier.swift
//  AirPodsRouter
//
//  Native Liquid Glass helpers (macOS 26 Tahoe).
//  Replaces the previous hand-rolled gradient "glass" with Apple's real
//  `glassEffect(_:in:)` material so cards refract/blend correctly and stay
//  consistent with system surfaces.
//

import SwiftUI

extension View {
    /// A rounded "card" surface using the system Liquid Glass material.
    func glassCard(cornerRadius: CGFloat = 18) -> some View {
        glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
    }

    /// A tinted Liquid Glass surface for accented/active cards.
    func glassCard(cornerRadius: CGFloat = 18, tint: Color) -> some View {
        glassEffect(.regular.tint(tint.opacity(0.55)), in: .rect(cornerRadius: cornerRadius))
    }

    /// Interactive Liquid Glass for tappable controls (scales/shimmers on press).
    func glassControl(cornerRadius: CGFloat = 12, tint: Color? = nil) -> some View {
        let glass: Glass = tint.map { .regular.tint($0.opacity(0.6)).interactive() } ?? .regular.interactive()
        return glassEffect(glass, in: .rect(cornerRadius: cornerRadius))
    }
}
