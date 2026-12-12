import Combine
import Foundation

/// One queue per window. A project snapshot lives here only until the receiving tab claims it.
@MainActor
final class MasterHandoff: ObservableObject {
    enum Tab { case midi, autoMaster, compare, master }

    struct Mix: Identifiable {
        let id = UUID()
        let projectID: UUID
        let song: MIDIComposition
        let title: String
        let range: Range<Int>?
        let tail: Bool
    }

    @Published var tab = Tab.midi
    @Published private(set) var incoming: Mix?
    @Published private(set) var warning: String?
    private var blocked: String?

    private var unavailable: String? {
        incoming == nil ? blocked : "Auto Master is opening a project. Wait for it to finish."
    }

    func update(busy: Bool, blind: Bool, pending: Bool) {
        if busy { blocked = "Wait for Auto Master to finish, or cancel its current render." }
        else if blind { blocked = "Finish the blind comparison in Auto Master first." }
        else if pending { blocked = "Apply or revert your changes in Auto Master first." }
        else { blocked = nil }
        if warning != nil && warning != blocked { warning = nil }
    }

    func checkAvailability() -> Bool {
        warning = unavailable
        return warning == nil
    }

    @discardableResult
    func send(_ mix: Mix) -> Bool {
        guard checkAvailability() else { return false }
        incoming = mix
        tab = .autoMaster
        return true
    }

    func take() -> Mix? {
        guard let incoming else { return nil }
        update(busy: true, blind: false, pending: false)
        self.incoming = nil
        return incoming
    }
}
