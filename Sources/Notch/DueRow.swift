import NotchCore
import SwiftUI

/// The next thing due, with a box to check it off.
struct DueRow: View {
    @ObservedObject var store: NotchStore
    let task: DueTask
    let more: Int
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let matte = Matte(scheme: scheme)
        let checked = store.checkedTasks.contains(task.id)
        HStack(spacing: 8) {
            Button { TickTickService.shared?.toggle(task) } label: {
                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14))
                    .foregroundStyle(checked ? Color(red: 0.2, green: 0.78, blue: 0.45) : matte.secondary)
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(checked ? "Undo" : "Mark as done")
            HStack(spacing: 8) {
                Text(task.title).font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(checked ? matte.tertiary : matte.primary).strikethrough(checked)
                    .truncationMode(.tail)
                Spacer(minLength: 8)
                if more > 0 {
                    Text("+\(more) more").font(.system(size: 11)).foregroundStyle(matte.tertiary).layoutPriority(1)
                }
                Text(task.label(at: Date())).font(.system(size: 11.5, weight: .medium)).foregroundStyle(matte.secondary)
                    .layoutPriority(1)
            }
            .lineLimit(1)
            .contentShape(Rectangle())
            .onTapGesture { TickTickService.shared?.open(task) }
            .help("Open in TickTick")
        }
        .padding(.leading, 8)
        .padding(.trailing, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(matte.card))
    }
}
