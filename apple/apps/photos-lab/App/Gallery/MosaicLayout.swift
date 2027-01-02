import CoreGraphics

struct Tiles {
    var frames: [CGRect]
    var height: CGFloat
}

enum MosaicLayout {
    private static let shortest: CGFloat = 0.72
    private static let tallest: CGFloat = 1.75
    private static let landscape: CGFloat = 1.25

    // Lays out oldest-at-bottom so new photos only shift the top edge; ratios are newest first.
    static func place(_ ratios: [CGFloat], columns: Int, width: CGFloat, gap: CGFloat) -> Tiles {
        guard columns > 0, width > gap * CGFloat(columns - 1) else {
            return Tiles(frames: Array(repeating: .zero, count: ratios.count), height: 0)
        }
        guard ratios.count >= columns * 2 else {
            return rows(ratios, columns: columns, width: width, gap: gap)
        }
        var narrow = Set<Int>()
        while true {
            var stack = Stack(columns: columns, width: width, gap: gap)
            for (index, ratio) in ratios.reversed().enumerated() {
                stack.add(ratio, canSpan: !narrow.contains(index))
            }
            let tiles = stack.leveled()
            guard let misfit = stack.misfit(in: tiles, ratios: ratios),
                narrow.insert(misfit).inserted
            else { return tiles }
        }
    }

    static func squares(_ count: Int, columns: Int, width: CGFloat, gap: CGFloat) -> Tiles {
        guard columns > 0, width > gap * CGFloat(columns - 1) else {
            return Tiles(frames: Array(repeating: .zero, count: count), height: 0)
        }
        let side = (width - gap * CGFloat(columns - 1)) / CGFloat(columns)
        let frames = (0..<count).map { index in
            CGRect(
                x: CGFloat(index % columns) * (side + gap),
                y: CGFloat(index / columns) * (side + gap), width: side, height: side)
        }
        return Tiles(frames: frames, height: frames.last?.maxY ?? 0)
    }

    private static func rows(
        _ ratios: [CGFloat], columns: Int, width: CGFloat, gap: CGFloat
    ) -> Tiles {
        let count = (ratios.count + columns - 1) / columns
        var frames: [CGRect] = [], y: CGFloat = 0
        for row in 0..<count {
            let photos = ratios[
                (ratios.count * row / count)..<(ratios.count * (row + 1) / count)]
            let space = width - gap * CGFloat(photos.count - 1), total = photos.reduce(0, +)
            let height = min(max(space / total, width * 0.25), width * 1.1)
            var x: CGFloat = 0
            for ratio in photos {
                let wide = space * ratio / total
                frames.append(CGRect(x: x, y: y, width: wide, height: height))
                x += wide + gap
            }
            y += height + gap
        }
        return Tiles(frames: frames, height: max(0, y - gap))
    }

    private struct Stack {
        let gap: CGFloat
        let unit: CGFloat
        var frames: [CGRect] = []
        var tops: [CGFloat]
        var last: [Int?]
        var sinceWide = 2

        init(columns: Int, width: CGFloat, gap: CGFloat) {
            self.gap = gap
            unit = (width - gap * CGFloat(columns - 1)) / CGFloat(columns)
            tops = Array(repeating: 0, count: columns)
            last = Array(repeating: nil, count: columns)
        }

        mutating func add(_ ratio: CGFloat, canSpan: Bool) {
            if ratio > landscape {
                sinceWide += 1
                if canSpan, sinceWide > 2, let pair = level() {
                    place(ratio, in: pair)
                    sinceWide = 0
                    return
                }
            }
            let column = tops.indices.reduce(0) { tops[$1] <= tops[$0] ? $1 : $0 }
            place(ratio, in: column...column)
        }

        private mutating func place(_ ratio: CGFloat, in columns: ClosedRange<Int>) {
            let top = columns.reduce(0) { max($0, tops[$1]) }
            for column in columns {
                if let above = last[column] { frames[above].size.height += top - tops[column] }
            }
            let span = CGFloat(columns.count), wide = span * unit + (span - 1) * gap
            let height = min(max(wide / ratio, unit * shortest), unit * tallest)
            frames.append(
                CGRect(
                    x: CGFloat(columns.lowerBound) * (unit + gap), y: top, width: wide,
                    height: height))
            for column in columns {
                tops[column] = top + height + gap
                last[column] = frames.count - 1
            }
        }

        private func level() -> ClosedRange<Int>? {
            let gaps = last.contains { $0 == nil }
            return tops.indices.dropLast().map { $0...($0 + 1) }
                .filter { pair in
                    if gaps { return pair.allSatisfy { last[$0] == nil } }
                    let top = max(tops[pair.lowerBound], tops[pair.upperBound])
                    return pair.allSatisfy { column in
                        tops[column] == top
                            || (!overhangs(column) && top - tops[column] < unit * 0.45)
                    }
                }
                .min {
                    max(tops[$0.lowerBound], tops[$0.upperBound])
                        < max(tops[$1.lowerBound], tops[$1.upperBound])
                }
        }

        private func overhangs(_ column: Int) -> Bool {
            guard let index = last[column], frames[index].width > unit * 1.5 else { return false }
            return last.filter { $0 == index }.count == 1
        }

        func misfit(in tiles: Tiles, ratios: [CGFloat]) -> Int? {
            if let column = tops.indices.first(where: overhangs) { return last[column] }
            let squeezed = Set(last.compactMap { $0 }).contains { index in
                let tile = tiles.frames[ratios.count - 1 - index]
                let shape = tile.width / tile.height, ratio = ratios[ratios.count - 1 - index]
                return min(shape / ratio, ratio / shape) < 0.55
            }
            guard squeezed else { return nil }
            return frames.indices.suffix(tops.count * 2).last { frames[$0].width > unit * 1.5 }
        }

        func leveled() -> Tiles {
            var frames = frames
            let ends = Set(last.compactMap { $0 })
            let average = tops.reduce(0, +) / CGFloat(tops.count) - gap
            let edge = ends.map { frames[$0].minY + unit * shortest }.reduce(average, max)
            for index in ends { frames[index].size.height = edge - frames[index].minY }
            return Tiles(
                frames: frames.reversed().map { frame in
                    CGRect(
                        x: frame.minX, y: edge - frame.maxY, width: frame.width,
                        height: frame.height)
                }, height: edge)
        }
    }
}
