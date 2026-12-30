import Access
import Machines
import XCTest
@testable import Tailterm

final class ConnectionTests: XCTestCase {
    /// Titles and actions from the design. No text names an address, a user or a key.
    func testEndingsSayWhatHappenedAndWhatToDo() {
        func ending(_ error: AccessError, wasOpen: Bool = false, approving: Bool = false,
                    asking: ConnectionEnding.Asking? = nil) -> ConnectionEnding {
            .failed(error, machine: "aurora", wasOpen: wasOpen, approving: approving, asking: asking)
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
