import Foundation
import Shell

extension TerminalInput {
    enum Write: CustomStringConvertible, CustomReflectable {
        case keys([KeyStroke], repeats: Int = 1, follow: Bool = true)
        case prepare(String)
        case answer(PasteRequest, Bool)
        var description: String { "Write" }
        var customMirror: Mirror { Mirror(self, children: [:]) }
    }

    /// A single ordered chain across prepare/decide/paste and key admission.
    /// Always capture the original authority, never borrow a later scene's.
    func enqueue(_ write: Write) {
        guard let lease else { return }
        let previous = tail
        let focus = keyboard.focus
        let period = period
        let session = session
        tail = Task { [weak self] in
            await previous?.value
            // A refusal only releases the original Shell question. It must
            // survive detachment, even if an approval was already queued.
            guard let self, self.period === period else {
                if case .answer(let request, _) = write {
                    _ = try? await session.decide(request, allow: false, lease: lease)
                }
                return
            }
            await InputPeriod.$current.withValue(period) {
                await self.submit(write, lease: lease, focus: focus, period: period)
            }
        }
    }

    private func submit(_ write: Write, lease: Lease, focus: UUID, period: InputPeriod) async {
        do {
            switch write {
            case .keys(let keys, let repeats, let follow):
                for _ in 0..<repeats {
                    for key in keys {
                        guard self.period === period else { return }
                        try await session.write(key, lease: lease)
                    }
                }
                if !follow { return }
            case .prepare(let text):
                guard focus == keyboard.focus, pending == nil else { return }
                switch try await session.preparePaste(text, lease: lease) {
                case .ignored: return
                case .ask(let request):
                    if self.period === period && keyboard.focus == focus {
                        pending = request
                    } else {
                        _ = try? await session.decide(request, allow: false, lease: lease)
                    }
                    return
                case .ready(let safe):
                    guard self.period === period, keyboard.focus == focus else { return }
                    try await session.paste(safe, lease: lease)
                }
            case .answer(let request, let allow):
                let approved = allow && keyboard.focus == focus
                guard let safe = try await session.decide(request, allow: approved, lease: lease),
                      self.period === period, keyboard.focus == focus else { return }
                try await session.paste(safe, lease: lease)
            }
            if self.period === period { toEnd() }
        } catch {
            if self.period === period { setLease(nil) }
        }
    }

    public func drain() async { await tail?.value }
}
