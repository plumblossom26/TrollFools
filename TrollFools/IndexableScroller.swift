//
//  IndexableScroller.swift
//  TrollFools
//
//  Created by 82Flex on 3/9/25.
//

import SwiftUI

struct IndexableScroller: View {
    let indexes: [String]
    @Binding var currentIndex: String?

    private static let feedback = UISelectionFeedbackGenerator()
    @GestureState private var isDragging: Bool = false

    var body: some View {
        VStack(spacing: 1) {
            ForEach(indexes, id: \.self) { index in
                Text(index)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(currentIndex == index ? .primary : .secondary)
                    .opacity(currentIndex == index ? 1.0 : 0.78)
                    .frame(width: 20, height: 14)
            }
        }
        .padding(.vertical, 4)
        .frame(width: 20)
        .contentShape(Rectangle())
        .overlay(
            GeometryReader { proxy in
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0, coordinateSpace: .local)
                            .updating($isDragging) { _, state, _ in
                                if !state {
                                    state = true
                                }
                            }
                            .onChanged { value in
                                updateIndex(forY: value.location.y, totalHeight: proxy.size.height)
                            }
                            .onEnded { _ in
                                clearIndex()
                            }
                    )
            }
        )
        .onChange(of: isDragging) { dragging in
            if !dragging {
                clearIndex()
            }
        }
        .onDisappear {
            clearIndex()
        }
    }

    private func updateIndex(forY y: CGFloat, totalHeight: CGFloat) {
        guard !indexes.isEmpty, totalHeight > 0 else { return }
        let clampedY = min(max(y, 0), totalHeight - 0.001)
        let rawIndex = Int((clampedY / totalHeight) * CGFloat(indexes.count))
        let safeIndex = min(max(rawIndex, 0), indexes.count - 1)
        let next = indexes[safeIndex]
        if currentIndex != next {
            currentIndex = next
            Self.feedback.selectionChanged()
            Self.feedback.prepare()
        }
    }

    private func clearIndex() {
        if currentIndex != nil {
            currentIndex = nil
        }
    }
}

// MARK: - Preview

struct IndexableScroller_Previews: PreviewProvider {
    static var previews: some View {
        IndexableScroller(
            indexes: ["★", "A", "B", "C", "D", "E", "F", "G", "H", "I", "J", "K", "L", "M", "N", "O", "P", "Q", "R", "S", "T", "U", "V", "W", "X", "Y", "Z", "#"],
            currentIndex: .constant(nil)
        )
    }
}
