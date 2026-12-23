import Foundation
import Testing

@testable import DShift

struct AppVariantTests {
    @Test func devAppKeepsItsOwnDataAndKeys() {
        let release = AppVariant(bundleIdentifier: "com.kylejeong2.dshift")
        let dev = AppVariant(bundleIdentifier: "com.kylejeong2.dshift.dev")
        #expect(release.dataFolderName == "DShift")
        #expect(release.keychainService == "com.kylejeong2.dshift")
        #expect(dev.dataFolderName != release.dataFolderName)
        #expect(dev.keychainService != release.keychainService)
    }

    @Test func onlyUnbundledRunsReadTheWorkingDirectoryDotenv() {
        let local = URL(fileURLWithPath: "/tmp/untrusted/.env")
        let files = {
            Config.dotenvFiles(variant: AppVariant(bundleIdentifier: $0), workingDirectory: "/tmp/untrusted")
        }
        #expect(files(nil).first == local)
        #expect(!files("com.kylejeong2.dshift").contains(local))
        #expect(!files("com.kylejeong2.dshift.dev").contains(local))
    }
}
