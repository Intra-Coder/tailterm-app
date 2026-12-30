extension PreviewDocument {
    public struct TextPart: Sendable {
        public let runs: [Run]
        /// Start of the displayed part in the Markdown source, in UTF-16.
        public let sourcePosition: Int
    }
}

extension PreviewDocument.Block {
    /// Bound the text passed to a single view. Soft breaks and style changes
    /// count by displayed characters, even when they arrive as separate runs.
    public func textParts() -> [PreviewDocument.TextPart] {
        let limit = 2048
        var parts: [PreviewDocument.TextPart] = []
        var runs: [PreviewDocument.Run] = []
        var length = 0

        func flush() {
            guard let first = runs.first else { return }
            parts.append(.init(runs: runs, sourcePosition: first.sourcePosition))
            runs = []
            length = 0
        }

        for run in self.runs {
            if Task.isCancelled { return [] }
            if run.image != nil {
                flush()
                runs.append(run)
                flush()
                continue
            }
            var rest = run.text[...]
            var position = run.sourcePosition
            while !rest.isEmpty {
                let room = limit - length
                let limitIndex = rest.index(rest.startIndex, offsetBy: room,
                                            limitedBy: rest.endIndex) ?? rest.endIndex
                let space: String.Index?
                if limitIndex == rest.endIndex {
                    space = nil
                } else {
                    // A space near the boundary is preferable. A distant one
                    // would leave a short fragment before a long unbroken word.
                    let window = rest.index(limitIndex, offsetBy: -min(128, room))
                    space = rest[window..<limitIndex].lastIndex(where: \.isWhitespace)
                }
                let end = space.map { rest.index(after: $0) } ?? limitIndex
                let piece = rest[..<end]
                runs.append(.init(text: String(piece), style: run.style, link: run.link, image: nil,
                                  sourcePosition: position))
                length += piece.count
                rest = rest[end...]
                if !rest.isEmpty {
                    // Only a literal run can exceed the limit. Escapes,
                    // entities and soft breaks each emit a short run.
                    position += piece.utf16.count
                    flush()
                } else if length == limit {
                    flush()
                }
            }
        }
        flush()
        return parts.isEmpty ? [.init(runs: [], sourcePosition: source.lowerBound)] : parts
    }
}
