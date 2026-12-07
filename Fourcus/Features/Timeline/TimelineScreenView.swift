import SwiftUI

/** The week and day screens: the queue on the left, the Gantt on the right. */
struct TimelineScreenView: View {
    @Bindable var model: AppModel

    var body: some View {
        HSplitView {
            QueueListView(model: model)
                .frame(minWidth: 320, idealWidth: 360, maxWidth: 460)
            GanttView(model: model)
                .frame(minWidth: 520)
        }
    }
}
