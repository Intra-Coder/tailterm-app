import Access
import Machines
import XCTest
@testable import Tailterm

final class ConnectionTests: XCTestCase {
    /// Titles and actions from the design. No text names an address, a user or a key.
    func testEndingsSayWhatHappenedAndWhatToDo() {
        func ending(_ error: AccessError, wasOpen: Bool = false, approving: Bool = false,
                    asking: ConnectionEnding.Asking? = nil) -> ConnectionEnding {
            .failed(error, machine: "aurora", wasOpen: wasOpen, approving: approving, asking: asking, terminal: true)
        }
        let general = "Não foi possível conectar a aurora"
        for error in [AccessError.vpnOff, .unreachable, .outsideTailnet, .loginRefused, .policyDenied, .unknownLoginUser, .dropped] {
            XCTAssertEqual(ending(error).title, general)
            XCTAssertNotNil(ending(error).text)
        }
        XCTAssertEqual(ending(.unknownLoginUser).second, .options)
        XCTAssertEqual(ending(.loginRefused).second, .back)
        XCTAssertEqual(ending(.dropped, wasOpen: true).title, "A conexão com aurora caiu")
        XCTAssertEqual(ending(.dropped, wasOpen: true).retry, "Reconectar")
        XCTAssertEqual(ending(.dropped, approving: true).title, "A conexão caiu durante a aprovação")
        for (asking, text) in [
            (ConnectionEnding.Asking.session, "A identidade não foi salva. A máquina pode encerrar a espera após alguns minutos. Conecte de novo e responda logo."),
            (.elsewhere, "A identidade não foi salva. A máquina pode encerrar a espera após alguns minutos. Conecte de novo e responda logo, aqui ou na outra janela."),
            (.firstSeed, "A lista não foi buscada. Conecte de novo e responda logo."),
        ] {
            XCTAssertEqual(ending(.dropped, asking: asking), ConnectionEnding(
                title: "A conexão caiu durante a confirmação", text: text, retry: "Conectar de novo", second: .back))
            // Only a drop. Every other cause has its own words.
            for error in [AccessError.unanswered, .declined, .cancelled, .unreachable, .trustWithdrawn, .trust(.writeFailed)] {
                XCTAssertEqual(ending(error, asking: asking), ending(error))
            }
        }
        XCTAssertEqual(ending(.approvalDenied).title, "O acesso a aurora não foi aprovado")
        XCTAssertNil(ending(.approvalDenied).text)
        XCTAssertEqual(ending(.approvalExpired).title, "O tempo para aprovar terminou")
        XCTAssertEqual(ending(.declined).title, "Você não confiou em aurora")
        XCTAssertEqual(ending(.trust(.declined)), ending(.declined))
        XCTAssertEqual(ending(.unanswered).title, "A confirmação expirou")
        // These end an open connection. The network has nothing to do with them.
        for error in [AccessError.machineRemoved, .identityReplaced, .trustWithdrawn] {
            XCTAssertNotEqual(ending(error, wasOpen: true).title, "A conexão com aurora caiu")
            XCTAssertFalse(ending(error, wasOpen: true).text?.contains("rede") ?? true)
        }
        // "A conexão foi encerrada." only after a connection was open.
        for error in [AccessError.machineRemoved, .identityReplaced] {
            XCTAssertEqual(ending(error, wasOpen: true).text?.hasPrefix("A conexão foi encerrada."), true)
            XCTAssertEqual(ending(error).text?.hasPrefix("O Tailterm não se conectou."), true)
            XCTAssertEqual(ending(error).title, ending(error, wasOpen: true).title)
        }
        XCTAssertNil(ending(.machineRemoved).retry)
        XCTAssertEqual(ending(.identityReplaced).text, "O Tailterm não se conectou. Tente de novo para usar a nova identidade.")
        XCTAssertEqual(ending(.identityReplaced).retry, "Tentar de novo")
        // Only the terminal ended. The connection was still up.
        for open in [false, true] {
            let ended = ending(.channelEnded, wasOpen: open)
            for words in ["caiu", "rede"] { XCTAssertFalse("\(ended.title) \(ended.text ?? "")".contains(words), words) }
            XCTAssertEqual(ended.title, open ? "Sessão encerrada" : "O terminal de aurora não abriu")
        }
        XCTAssertEqual(ending(.channelEnded).text, "A máquina fechou o terminal antes de responder. O comando pode ter sido executado.")
        XCTAssertEqual(ending(.channelRefused).title, "O terminal de aurora não abriu")
        XCTAssertEqual(ending(.channelRefused).text, "A máquina recusou abrir o terminal.")
        for error in [AccessError.channelEnded, .channelRefused] {
            XCTAssertEqual(ending(error).retry, "Tentar de novo")
            XCTAssertEqual(ending(error).second, .back)
        }
        XCTAssertEqual(ConnectionEnding.disconnected("aurora").title, "Desconectado de aurora")
    }

    func testFingerprintKeepsEveryCharacterInGroups() throws {
        let line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f"
        let key = try XCTUnwrap(HostKeyBlob(openSSH: line)).display
        XCTAssertEqual(key.kind, "Ed25519")
        XCTAssertEqual("SHA256:" + key.groups.replacingOccurrences(of: " ", with: ""), key.fingerprint)
        XCTAssertEqual(key.groups.split(separator: " ").map(\.count), Array(repeating: 4, count: 10) + [3])
    }
}
