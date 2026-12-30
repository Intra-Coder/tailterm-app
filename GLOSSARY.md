# Tailterm

The owner's own tailnet machines and the terminal sessions opened to them from a phone. It exists so the owner can reach any of their machines over SSH without managing passwords or keys.

## Language

### Machines

**Machine**:
A tailnet node that accepts SSH and appears in the app's list. It can run Linux or macOS and can be online or offline.
_Avoid_: Host, peer, node, device, server

**Seed**:
A Machine the app queries to learn the list of Machines. Seeds form an ordered, user-editable list; the first one that answers is used.

### Access

**Session**:
One SSH connection with an interactive terminal, shown in one tab.
_Avoid_: Connection, tab, shell

**Approval**:
The browser authorization that Tailscale SSH check mode requires before a Session opens. It stays valid for a period after it is granted.

**Login user**:
The local account a Session logs in as on a Machine. It defaults to `alex` on Linux and `macuser` on macOS, and can be overridden per Machine.

**File browser**:
The view of one Machine's folders and files over SFTP, opened from the Machine list or a Session as the Login user. It holds one SSH connection of its own and is not a Session. The File browser module handles browsing and access state, using Remote files for the connection and file operations.
_Avoid_: Session, tab

### Remote access

**Remote screen**:
The VNC view of one Machine opened by **Tela remota** in the Machine list. It is not a Session, tab or File browser: it holds one attempt to the Machine's VNC port, asks for the VNC password only while the server requires it, and ends when the owner leaves, the app really goes to the background, or its verified private route goes away.
_Avoid_: Session, tab, desktop, remote desktop
