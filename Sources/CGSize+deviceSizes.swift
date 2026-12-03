@MainActor
extension CGSize {
    // smartphones:
    nonisolated static let samsungGalaxyJ5 = CGSize(width: 1280 / 2.0, height: 720 / 2.0)
    nonisolated static let samsungGalaxyS5 = CGSize(width: 1920 / 3.0, height: 1080 / 3.0)
    nonisolated static let samsungGalaxyS7 = CGSize(width: 2560 / 4.0, height: 1440 / 4.0) // 1080p 1.5x Retina
    nonisolated static let samsungGalaxyS8 = CGSize(width: 2960 / 4.0, height: 1440 / 4.0)
    // Roughly the Pixel 7 Pro logical viewport, but as clean 8-aligned integers: a fractional/odd
    // render-target width misaligns the video texture pitch (diagonal-stripe artefacts).
    nonisolated static let pixel7Pro = CGSize(width: 896, height: 416)

    // tablets:
    nonisolated static let nexus9 = CGSize(width: 2048 / 2.0, height: 1536 / 2.0)
    nonisolated static let huaweiM3lite = CGSize(width: 1920 / 2.0, height: 1200 / 2.0)
    nonisolated static let samsungGalaxyTabS_T800 = CGSize(width: 2560 / 2.0, height: 1600 / 2.0)
    nonisolated static let samsungGalaxyTab10 = CGSize(width: 1280 / 1.0, height: 800 / 1.0)
    nonisolated static let samsungGalaxyTabA_T380 = CGSize(width: 1280 / 1.0, height: 800 / 1.0)
    nonisolated static let samsungGalaxyTabA_T580 = CGSize(width: 1920 / 1.0, height: 1200 / 1.0)

    // change orientation if needed
    var landscape: CGSize {
        if self.width >= self.height {
            return self
        } else {
            return CGSize(width: self.height, height: self.width)
        }
    }

    var portrait: CGSize {
        if self.width <= self.height {
            return self
        } else {
            return CGSize(width: self.height, height: self.width)
        }
    }
}
