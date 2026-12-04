import Testing
@testable import UIKit

struct StringPathExtensionTests {
    /// What Foundation's `URL.deletingPathExtension()` gives for each path.
    @Test(arguments: [
        ("dir/file.txt", "dir/file"),
        ("dir/.config", "dir/.config"),
        ("file.tar.gz", "file.tar"),
        ("a.b/c", "a.b/c"),
        (".config", ".config"),
        ("plain", "plain"),
        ("file.", "file."),
        ("..", ".."),
        ("dir/..", "dir/.."),
        ("dir/file.txt/", "dir/file"),
        ("..txt", "..txt"),
        ("a/...txt", "a/...txt"),
        ("..a.b", "..a"),
        ("plain/", "plain"),
    ])
    func removesOnlyTheLastComponentsExtension(path: String, expected: String) {
        #expect(path.pathWithoutExtension == expected)
    }
}
