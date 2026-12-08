extension String {
    /// The path without its last component's extension, as Foundation's `URL.deletingPathExtension().path` gives it.
    ///
    /// A component that ends in a dot, or has only dots before its last one, has no extension, as in `file.`,
    /// `.config`, `..` and `..txt`. Slashes after the last component are dropped, as `URL.path` drops them.
    var pathWithoutExtension: String {
        guard let lastNameIndex = lastIndex(where: { $0 != "/" }) else {
            return self
        }

        let path = self[...lastNameIndex]
        let componentStart = path.lastIndex(of: "/").map { index(after: $0) } ?? startIndex
        let component = path[componentStart...]
        guard
            let dotIndex = component.lastIndex(of: "."),
            component[..<dotIndex].contains(where: { $0 != "." }),
            dotIndex < lastNameIndex
        else {
            return String(path)
        }

        return String(path[..<dotIndex])
    }
}
