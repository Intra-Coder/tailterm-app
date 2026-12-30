package tech.intrador.tailterm.fakessh

import java.io.File
import java.time.Duration
import org.apache.sshd.client.SshClient
import org.apache.sshd.client.keyverifier.AcceptAllServerKeyVerifier
import org.apache.sshd.sftp.client.SftpClientFactory
import org.apache.sshd.sftp.common.SftpException
import org.junit.Assert.assertEquals
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * The fake refuses a plain SFTP rename over an existing file, as Tailscale's SFTP server does
 * from pkg/sftp v1.13.13 on, so a client cannot pass its tests by relying on that rename.
 */
class FakeSftpRenameTest {
    @get:Rule
    val temporary = TemporaryFolder()

    @Test
    fun aPlainRenameOverAnExistingFileIsRefusedAndLeavesBothFiles() {
        val root = temporary.newFolder("home")
        File(root, "note.md").writeText("original\n")
        File(root, ".note.md.new").writeText("replacement\n")

        FakeTailscaleSshServer(sftpRoot = root.toPath()).use { server ->
            SshClient.setUpDefaultClient().apply {
                serverKeyVerifier = AcceptAllServerKeyVerifier.INSTANCE
                start()
            }.use { client ->
                client.connect("alex", server.host, server.port).verify(Duration.ofSeconds(5)).session.use { session ->
                    session.auth().verify(Duration.ofSeconds(5))
                    SftpClientFactory.instance().createSftpClient(session).use { sftp ->
                        try {
                            sftp.rename("/.note.md.new", "/note.md")
                            fail("A plain SFTP rename replaced an existing file")
                        } catch (expected: SftpException) {
                            // Refused, as Tailscale's server refuses it.
                        }
                        // Over a name that does not exist yet, the plain rename still works.
                        sftp.rename("/.note.md.new", "/other.md")
                    }
                }
            }
        }

        assertEquals("original\n", File(root, "note.md").readText())
        assertEquals("replacement\n", File(root, "other.md").readText())
    }
}
