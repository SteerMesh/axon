import SwiftUI

/// The action cards: the primary UI after a reply. The first action is emphasised and
/// full width; the rest sit in a two-column grid (one column at accessibility sizes).
struct ActionGrid: View {
    let actions: [PAAction]
    let isQuick: Bool
    let onTap: (PAAction) -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        if !actions.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                if isQuick {
                    Text("Try asking")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityAddTraits(.isHeader)
                }
                let first = actions[0]
                ActionCard(action: first, emphasised: !isQuick, showsDetail: !isQuick) { onTap(first) }
                let rest = Array(actions.dropFirst())
                if !rest.isEmpty {
                    // Not lazy: there are at most a few cards, and a lazy grid inside the
                    // home ScrollView leaves off-screen rows unbuilt (and unreachable).
                    let perRow = typeSize.isAccessibilitySize ? 1 : 2
                    Grid(horizontalSpacing: 12, verticalSpacing: 12) {
                        ForEach(Array(stride(from: 0, to: rest.count, by: perRow)), id: \.self) { start in
                            GridRow {
                                ForEach(rest[start..<min(start + perRow, rest.count)]) { action in
                                    ActionCard(action: action, emphasised: false, showsDetail: !isQuick) { onTap(action) }
                                }
                                if rest.count - start < perRow {
                                    // Sized horizontally, so a lone card keeps half the row.
                                    Color.clear.gridCellUnsizedAxes(.vertical)
                                }
                            }
                        }
                    }
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(isQuick ? "Suggestions" : "Actions")
        }
    }
}

struct ActionCard: View {
    /// Links show in full. Copy and message texts are shown in full in their confirm or
    /// compose sheet before anything happens, so the card may shorten them.
    nonisolated static func detailLineLimit(_ kind: PAAction.Kind) -> Int? {
        switch kind {
        case .openURL, .openPR, .createEvent, .createReminder, .call, .reply: nil
        case .copy, .composeMessage: 4
        }
    }

    let action: PAAction
    let emphasised: Bool
    let showsDetail: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Image(systemName: ActionDescription.symbol(for: action.kind))
                        .font(.title2.weight(.semibold))
                        .frame(minWidth: 32)
                    Text(action.label)
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                }
                if showsDetail {
                    Text(ActionDescription.detail(for: action.kind))
                        .font(.footnote)
                        .multilineTextAlignment(.leading)
                        .opacity(0.85)
                        .lineLimit(Self.detailLineLimit(action.kind))
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .foregroundStyle(emphasised ? Color.white : Color.primary)
            .background(emphasised ? AnyShapeStyle(Color.accentColor.gradient)
                                   : AnyShapeStyle(Color(.secondarySystemBackground)),
                        in: .rect(cornerRadius: 20))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(action.label). \(ActionDescription.detail(for: action.kind))")
        .accessibilityIdentifier("action-\(action.id)")
    }
}
