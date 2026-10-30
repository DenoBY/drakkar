import Foundation
import Testing

@testable import DrakkarUI

@MainActor
struct PictureZoomTests {
    @Test("An image larger than the view fits, a smaller one opens at 100%; SVG and PDF always fit")
    func initial() {
        #expect(PictureZoom.initial(fitScale: 0.6, alwaysFits: false) == .fit)
        #expect(PictureZoom.initial(fitScale: 3, alwaysFits: false) == .scale(1))
        #expect(PictureZoom.initial(fitScale: 3, alwaysFits: true) == .fit)
    }

    @Test("− and + step through 10%…1600% from the scale shown; the ends have no step")
    func steps() {
        let fitted = PictureZoom.fit
        #expect(fitted.stepIn(fitting: 0.62) == .scale(0.67))
        #expect(fitted.stepOut(fitting: 0.62) == .scale(0.5))
        #expect(PictureZoom.scale(1).stepIn(fitting: 0.5) == .scale(1.25))
        #expect(PictureZoom.scale(16).stepIn(fitting: 1) == nil)
        #expect(PictureZoom.scale(0.1).stepOut(fitting: 1) == nil)
        #expect(PictureZoom.scale(40).chosen == 16)
        #expect(PictureZoom.scale(0.01).chosen == 0.1)
    }

    @Test("1:1 lights at 100% whether fitted or chosen")
    func actualSize() {
        #expect(PictureZoom.scale(1).isActualSize(fitting: 0.3))
        #expect(PictureZoom.fit.isActualSize(fitting: 1))
        #expect(!PictureZoom.fit.isActualSize(fitting: 0.5))
    }

    @Test("Fit keeps the margin on every side; a picture without size divides by nothing")
    func fitScale() {
        let picture = CGSize(width: 1024, height: 1024)
        let area = CGSize(width: 848, height: 560)
        #expect(PictureZoom.fitScale(of: picture, in: area, margin: 24) == 0.5)
        #expect(PictureZoom.fitScale(of: .zero, in: area, margin: 24) == 1)
        #expect(PictureZoom.fitScale(of: CGSize(width: 1, height: 1), in: area, margin: 24) == 16)
        #expect(PictureZoom.fitScale(of: picture, in: .zero, margin: 24) == 0.1)
    }

    @Test("An SVG fits up to 400%; a smaller fit is its own")
    func svgFit() {
        let icon = CGSize(width: 56, height: 40)
        let area = CGSize(width: 848, height: 560)
        #expect(PictureZoom.fitScale(of: icon, in: area, margin: 24, upTo: PictureZoom.largestSVGFit) == 4)
        let large = CGSize(width: 1600, height: 1024)
        #expect(PictureZoom.fitScale(of: large, in: area, margin: 24, upTo: PictureZoom.largestSVGFit) == 0.5)
    }

    @Test("A PDF fits its widest page with a margin on each side")
    func fitWidth() {
        #expect(PictureZoom.fitWidthScale(of: 595, in: 1238, margin: 24) == 2)
        #expect(PictureZoom.fitWidthScale(of: 0, in: 800, margin: 24) == 1)
    }

    @Test("The percent is whole")
    func percent() {
        #expect(PictureZoom.percent(0.5) == "50%")
        #expect(PictureZoom.percent(0.333) == "33%")
        #expect(PictureZoom.percent(16) == "1600%")
    }
}
