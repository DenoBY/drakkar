import DrakkarModel
import Testing

struct NoisePathsTests {
    @Test("Tool folders are noise at any depth")
    func anywhere() {
        #expect(NoisePaths.isNoise(".idea/workspace.xml"))
        #expect(NoisePaths.isNoise("web/node_modules/react/index.js"))
        #expect(NoisePaths.isNoise("app/__pycache__/x.pyc"))
        #expect(NoisePaths.isNoise("tools/venv/bin/python"))
        #expect(NoisePaths.isNoise("assets/.DS_Store"))
        #expect(!NoisePaths.isNoise("src/main.swift"))
        #expect(!NoisePaths.isNoise("docs/node_modules.md"))
    }

    @Test("Build folders are noise only at the repository root")
    func rootOnly() {
        #expect(NoisePaths.isNoise("vendor/autoload.php"))
        #expect(NoisePaths.isNoise("build/out.o"))
        #expect(NoisePaths.isNoise("coverage/lcov.info"))
        #expect(!NoisePaths.isNoise("resources/views/vendor/mail/html.blade.php"))
        #expect(!NoisePaths.isNoise("src/build/Builder.swift"))
        #expect(!NoisePaths.isNoise("dist"))
    }

    @Test("A folder path ends with a slash: a root build folder is noise, a nested one is not")
    func folderPaths() {
        #expect(NoisePaths.isNoise("target/"))
        #expect(NoisePaths.isNoise("web/.venv/"))
        #expect(!NoisePaths.isNoise("resources/views/vendor/"))
        #expect(!NoisePaths.isNoise("Sources/"))
    }

    @Test("Excluded folders match whatever their case, at the root or anywhere")
    func excluded() {
        #expect(NoisePaths.isExcluded("Vendor/x"))
        #expect(NoisePaths.isExcluded("ios/Pods/"))
        #expect(NoisePaths.isExcluded("DerivedData/"))
        #expect(NoisePaths.isExcluded("app/Carthage/Build/x"))
        #expect(NoisePaths.isExcluded("web/Node_Modules/react/index.js"))
        #expect(NoisePaths.isExcluded("BUILD/"))
        #expect(!NoisePaths.isExcluded("resources/views/vendor/"))
        #expect(!NoisePaths.isExcluded("src/Build/Builder.swift"))
        #expect(!NoisePaths.isExcluded("Sources/"))
        #expect(!NoisePaths.isExcluded("dist"))
        #expect(!NoisePaths.isExcluded("docs/node_modules"))
    }

    @Test("In a folder of several repositories the root-only names count from each repository's root too")
    func excludedFromRoots() {
        #expect(NoisePaths.isExcluded("web/vendor/", roots: ["api/", "web/"]))
        #expect(NoisePaths.isExcluded("web/Build/out.js", roots: ["web/"]))
        #expect(NoisePaths.isExcluded("vendor/", roots: ["web/"]))
        #expect(!NoisePaths.isExcluded("web/resources/views/vendor/", roots: ["web/"]))
        #expect(!NoisePaths.isExcluded("web/vendor/", roots: []))
        #expect(!NoisePaths.isExcluded("docs/vendor/", roots: ["web/"]))
    }

    @Test("The always hidden names are not excluded folders, and Review's noise keeps its case")
    func excludedApart() {
        #expect(!NoisePaths.isExcluded(".git/"))
        #expect(!NoisePaths.isExcluded("assets/.DS_Store"))
        #expect(!NoisePaths.isNoise("Vendor/x"))
        #expect(!NoisePaths.isNoise("ios/Pods/"))
    }
}
