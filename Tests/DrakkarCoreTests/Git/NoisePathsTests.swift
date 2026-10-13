import DrakkarCore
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

    @Test("Directory scan treats root-only names as noise")
    func directoryNames() {
        #expect(NoisePaths.isNoiseDirectory(named: "target"))
        #expect(NoisePaths.isNoiseDirectory(named: ".venv"))
        #expect(!NoisePaths.isNoiseDirectory(named: "Sources"))
    }
}
