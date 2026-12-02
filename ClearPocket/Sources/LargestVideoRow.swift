import SwiftUI
import Foundation

struct LargestVideoRow: View {
    let index: Int
    let bytes: Int64

    var body: some View {
        let rankText: String = "第 \(index + 1) 大影片"
        let sizeText: String = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)

        VStack(alignment: .leading, spacing: 5) {
            Text(rankText)
                .font(.headline)
                .foregroundStyle(.primary)
            Text(sizeText)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }
}
