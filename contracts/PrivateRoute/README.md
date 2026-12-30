# Rota da Tela remota · P-144 a P-151

**Alto risco. Produção bloqueada.** O app não depende desta rota. Nenhum ID tem aceite
de porte. Ainda faltam T41 e T42, a ponte Apple, a tela e as provas em aparelho.

## Uma visita

A cena serializa as ações e guarda a tentativa atual até terminar a limpeza.
Para trocar, inclusive com senha pendente, pedir a saída **fora** do laço.
Mudar apenas a referência não acorda uma espera em `next()`.

```swift
// Ação da cena. A tentativa atual continua sendo a mesma até concluirTentativa.
func pedirTroca() async {
    guard currentAttempt != nil else {
        iniciarTentativa()
        return
    }
    await sair(.troca)
}

func sair(_ motivo: Saida) async {
    trocaPendente = motivo == .troca
    guard let attempt = currentAttempt else { return }
    if motivo == .background && attempt.approval == .pending { return }
    saida = motivo
    if let control = activeControl { // desde a primeira imagem
        control.handle(motivo == .background ? .background : .leave)
    } else if let screen = activeScreen {
        if motivo == .background { await screen.background() }
        else { await screen.close() }
    } else {
        cancelarAbertura?()
    }
}

// A cena já conferiu a causa final e descartou qualquer troca proibida.
func concluirTentativa(_ attempt: RouteAttempt) {
    guard attempt === currentAttempt else { return }
    let iniciarOutra = trocaPendente
    activeScreen = nil
    activeControl = nil
    cancelarAbertura = nil
    trocaPendente = false
    saida = nil
    currentAttempt = nil
    if iniciarOutra { iniciarTentativa() }
}

// Consumidor da cena. As tarefas de abertura são canceláveis separadamente.
let route = PrivateRoute(access: access)
let attempt = RouteAttempt(machine, port: port)
currentAttempt = attempt
let link: VerifiedLink
do {
    let login = Task { try await route.connect(attempt, ui: window, lost: lost) }
    cancelarAbertura = { login.cancel() }
    link = try await login.value
} catch {
    registrarErro(attempt, error)
    concluirTentativa(attempt)
    return
}
guard attempt === currentAttempt, saida == nil, !Task.isCancelled else {
    await link.close()
    conferirPerda(attempt, await link.loss)
    concluirTentativa(attempt)
    return
}
let opening = Task { await RemoteScreen.open(link) }
cancelarAbertura = { opening.cancel() }
guard let screen = await opening.value else { return } // outro consumidor já é dono
activeScreen = screen
if saida == .background { await screen.background() }
else if saida != nil { await screen.close() }
while let event = await screen.next() {
    if case .closed(let cause) = event {
        registrarFim(attempt, cause)
        break
    }
    if attempt === currentAttempt, saida == nil { handle(event) }
}
await screen.close()
await link.close()
conferirPerda(attempt, await link.loss)
concluirTentativa(attempt)
```

Sem tentativa em curso, inclusive na tela de fim, iniciar direto.
`iniciarTentativa` instala a nova tentativa antes de suspender. Ao concluir,
limpar a saída registrada (inicialmente nula) e os demais campos também nos
caminhos de erro e de enlace tardio.
Reabrir a mesma Máquina durante a limpeza mostra “Encerrando a conexão anterior…”
e guarda um único pedido, sujeito às mesmas regras de Reconectar.

O consumidor da cena continua ativo até o fim. Para Cancelar, Voltar, fechar a janela ou
segundo plano (salvo Aprovação pendente), registrar a saída sem agendar troca e agir conforme
[o motivo](../RemoteScreen/README.md#ações-depois-de-closed). Conferir a saída registrada,
inclusive troca, logo após cada retorno.
Se houve saída durante `connect`, fechar o enlace sem abrir o motor. Se foi durante
`open`, fechar o motor retornado e consumir até `closed`, sem apresentar o pedido de senha.
Cancelar a tarefa já terminada não tem efeito. Depois da primeira imagem, enviar
`background` ao Controle para segundo plano e `leave` nas demais saídas. Só `concluirTentativa` libera a troca. Chamá-lo também
após erro de `connect` ou fechamento do enlace tardio, sem esperar um evento
do motor que não foi aberto. Conferir a causa retida antes de iniciar outra tentativa.

Mostrar o fim na hora. Reconectar espera terminar o fechamento da tentativa anterior:
antes da entrega, aguardar o retorno de `connect` e, se vier um enlace tardio,
de `link.close()`. Depois da entrega, aguardar `closed`, `screen.close()` e por
último `link.close()`, que espera a liberação do SSH.
Um toque em Reconectar nesse intervalo fica registrado uma vez e mostra
“Encerrando a conexão anterior…”. Voltar continua disponível e descarta o toque.
Voltar, ir para segundo plano ou fechar a janela descarta qualquer troca pendente,
inclusive Reconectar, reabrir a Máquina ou trocar a porta. Conservar a última porta
válida escolhida durante a visita, mesmo se a troca ainda aguardava a limpeza.
Retomar a cena não inicia outra tentativa.
Se chegar divergência de chave, ela substitui a tela e cancela o Reconectar pendente.

Depois de `closed`, a chamada final a `link.close()` aguarda a liberação do SSH
mesmo se o motor já estava fechando e uma segunda chamada a `screen.close()`
voltou cedo. Um aviso de cancelamento da limpeza não altera o fim publicado.
Ver `switchingWhilePasswordIsPendingClosesSSH` e `switchingFromFinishedVisitStartsLive`.

- A cena mantém uma única tarefa de `next()` desde a abertura até `closed`.
  Recriar a vista só relê o estado da cena, inclusive o pedido de senha.
  Registrar a ação antes de cancelar. Se Cancelar coincidir com o retorno
  de `connect`, fechar o enlace tardio sem iniciar o motor. A cena mostra o
  fim pela ação registrada, sem esperar por `closed`, que pode nunca existir.
  Respeitar uma causa anterior e qualquer divergência de chave. Ver
  [Tela remota](../RemoteScreen/README.md).
- A visita guarda a última porta válida. Começa com `RemotePort.standard` (5900).
  `RemotePort(text)` apara espaços externos e exige só dígitos ASCII, de 1 a 65535.
  Se vier nil, corrigir o campo antes de criar a tentativa. Cancelar o campo ou a
  tentativa preserva a última porta válida. Repetir usa essa porta com **nova**
  tentativa e nova janela de Acesso. Para mudar, esperar fechar a anterior.
- `RouteAttempt` fixa Máquina e porta. É uma referência de uso único. Comparar por
  `===`, inclusive no callback `lost(attempt, error)`. Descartar avisos antigos.
  Antes de entregar o enlace, cancelar a tarefa de `connect`. Depois, chamar
  `link.close()`, ou `screen.close()` e `screen.background()` conforme a saída.
  Ao receber resultado atrasado, fechá-lo. O segundo consumidor não fecha o enlace
  que já tem dono. Cancelar a tarefa em `next()` fecha o SSH. Descartar a visita
  só garante o fechamento do SSH sem tarefa suspensa em `next()` ou na admissão.
  Sair do laço sempre passa por `screen.close()`, inclusive ao mudar de tentativa.
  `link.close()` avisa `lost` com `cancelled`. Após a entrega ao motor, Cancelar
  usa `screen.close()` antes do primeiro quadro e `leave` no Controle depois. A visita encerra com `closedByOwner` sem anunciar uma perda. Nunca há nova discagem automática.
- Só `SSHAccess` recebe o destino SSH e o usuário configurado. A finalidade leva a porta
  uma vez. `openLoopback()` não recebe parâmetros. A verificação do blob em Machines
  e Access precede a autenticação. Um login dedicado abre só `direct-tcpip` para
  **127.0.0.1 na Máquina**, mesmo sobre SSH IPv6. Não há escuta, VNC direto, proxy
  ou segundo destino. [Acesso](../Access/README.md) e [Transporte](../Transport/README.md)
  mantêm R02, R06 e R07, inclusive filtro dos literais, algoritmo, login e Aprovação.
- `VerifiedLink` só nasce após abertura confirmada. O primeiro `RemoteScreen.open`
  toma o fluxo, inicia um motor e recebe até uma perda anterior à chamada. O segundo
  devolve nil. O fluxo fica restrito à interface de integração do motor. A perda
  invalida o uso, libera leitura, escrita e canal, fecha SSH e permanece em `link.loss`.
  A consulta de perda usa apenas registros locais, mesmo durante o fechamento do SSH.
  O observador da rota identifica a tentativa e guarda a causa detalhada. O evento
  terminal do motor encerra a visita uma vez. O adaptador conserva a resposta revogável
  até a vez de escrever em Access. O empréstimo síncrono dos 16 bytes termina
  antes da chamada bloqueante. Durante a leitura do resultado, a queda genérica
  do SSH ou o EOF vêm depois dos bytes já recebidos. Uma recusa completa
  continua sendo senha incorreta, inclusive se o fechamento bloquear. O aviso `lost` não deve substituir o evento terminal
  do motor. Antes de fechar o enlace, o motor consulta a perda e publica a
  causa. Só um fim genérico (`dropped` ou `unreachable`) admite substituição por
  perda de rota, cancelamento, troca de identidade, remoção da Máquina ou prazo.
  Em renegociação vale a divergência,
  inclusive com a senha pendente ou após o primeiro quadro.
- 30 s de rede desde antes de entrar em Access. O limite externo continua durante
  DNS, TCP, chave, autenticação e abertura do canal. Nessa visita substitui os
  dois temporizadores de DNS e da primeira chave de Access. O fim segue
  [uma só causa](#uma-só-causa). Cada discagem TCP da visita
  dispõe de até 15 s, incluindo a fila antes de iniciar TCP. Uma discagem
  expirada fecha em paralelo com o login vencedor, sem poder iniciar SSH. O aviso síncrono do primeiro banner de Aprovação validado
  pausa a conta até o evento de login, sem depender da entrega à janela. O prazo
  da Aprovação no transporte continua valendo. A rota vigia o prazo até anexar o
  motor. O motor recebe o restante no mesmo relógio, desconta só a espera da senha
  e encerra a contagem em `connected`.

## Uma só causa

Login, enlace e rota escrevem no mesmo registro da tentativa (`EndRecord`, em Access).
Só ele decide a causa, e registrar não espera nem fecha nada: o fechamento vem depois.

1. **Do toque até a entrega ao motor vale a primeira causa registrada**, venha do SSH,
   da confiança, da rota, do prazo ou do cancelamento. Um fechamento demorado não a troca.
2. **Única exceção: a divergência da chave.** Ela substitui qualquer outra causa, mesmo
   quando chega depois, enquanto a conexão ainda fecha. Nada a substitui. É a regra 1 da
   [Tela remota](../RemoteScreen/README.md), e aqui vale desde o toque.
3. O prazo conta pelo relógio, não pelo alarme. Se ele venceu antes de outra causa ser
   registrada, a causa é `timeout`, ainda que o alarme acorde depois.
4. **A causa vale desde que acontece.** A falha do último endereço é registrada antes de as
   discagens fecharem. Remoção da Máquina, redefinição e cancelamento contam mesmo antes de
   Machines abrir a tentativa. O limite de 30 s do login conta quando a chave chega: chave
   depois dele não abre pergunta nem grava nada, e só a divergência ainda vale. O teto externo de
   30 s da rota, vencido com o alarme atrasado, também não confirma chave nem começa o login: ver
   [a conferência antes de cada efeito](../Access/README.md#uma-só-causa).

| Primeira causa | Chega depois, com a conexão fechando | Causa final |
| --- | --- | --- |
| Divergência | Qualquer outra | Divergência |
| Qualquer outra | Divergência | **Divergência** |
| Confiança retirada, rota perdida, prazo, cancelamento, recusa do login ou queda | Outra destas seis | A primeira |

Uma conexão que terminou sozinha (rota perdida, recusa ou queda) já não apresenta chave.
Depois dela só chega a divergência de uma conferência que já estava em curso, e esta vale.

**Onde a regra termina.** O instante é `RemoteScreen.open`, quando o fluxo é anexado ao
motor. A causa registrada antes desse instante é a do fim, mesmo que o motor aceite um
cancelamento antes de publicá-la. A partir dele quem decide a causa da tela são as regras
1 a 3 e [RL1 a RL8](../RemoteScreen/README.md#provas-da-segunda-rodada) do motor: uma
causa própria do motor vale mais que uma perda só retida no enlace (RL3). `link.loss`
continua com a primeira causa do enlace, e só a divergência a substitui.

`lost` avisa a causa uma vez. Só volta a avisar se uma divergência a substituiu.
A confiança é ouvida por um observador síncrono de Machines, que só registra a causa.
Ele sai no fim da tentativa ou, se ela deu um enlace, no fim do enlace.

## Estados e ações para a próxima fatia

Em toda linha com Sim, oferecer **Reconectar** e **Voltar**. Usar os
[textos dos fins](../RemoteScreen/README.md#textos-dos-fins).

**Segundo plano com a Aprovação pendente** (`attempt.approval == .pending`)
não encerra a tentativa. Não registrar saída, cancelar o login, abrir outra página
nem renovar o prazo da Aprovação. Vale o aviso síncrono do transporte, mesmo
se a página ainda estiver visível depois do login. Se a Aprovação for concedida
antes da volta, a conexão segue até o pedido de senha e espera ali, com o prazo
de rede pausado. Ao voltar:

- Aprovação ainda pendente: **Verificando a conexão…** e, viva, o painel e a mesma página.
- Aprovada e ainda abrindo: a página fecha e aparece **Conectando a {máquina}…**, com **Cancelar**.
- Já no pedido de senha: a página fecha e aparece o pedido, com o campo vazio.
- Caiu com a Aprovação pendente (`.access(.dropped)` com `attempt.approval == .interrupted`):
  **A conexão caiu durante a aprovação**.
- Aprovada, mas caiu, perdeu a rota ou passou do prazo antes da volta
  (`dropped`, `routeLost`, `unreachable` ou `timeout`): **Tela remota encerrada**,
  com o texto de segundo plano. Não orientar a conferir a porta nem dizer que a
  máquina demorou. Identidade trocada e recusas da Máquina mantêm o próprio aviso.
  As demais causas, inclusive expiração da Aprovação, também conservam seu aviso.
- Depois da volta, uma nova ida ao segundo plano segue a regra geral: encerra,
  salvo se a Aprovação ainda estiver pendente.

Fora da espera, inclusive se a concessão veio antes de ir para segundo plano,
registrar `background`, cancelar a abertura ou enviar a ação de segundo plano
ao motor ou Controle. Mostrar o fim por segundo plano com Reconectar e Voltar.
Respeitar a causa anterior e a divergência de chave.

Na tabela abaixo, a regra da concessão no fundo tem precedência sobre as orientações
gerais de queda, rota, prazo e porta. Sair e cancelar nunca iniciam outra tentativa. A janela não exibe nem registra
texto de erro vindo do servidor. Só apresenta a URL de Aprovação validada e os
detalhes de identidade previstos no contrato de Acesso.

| Estado ou causa | Repetir | O que oferecer |
| --- | --- | --- |
| Porta inválida | Não | Corrigir antes de consultar DNS |
| Discagem, conferência, login, canal ou negociação | Não | Cancelar |
| Aprovação | Não | Aprovar no Tailscale, reabrir a mesma página ou cancelar, sem pedir senha VNC |
| Pedido de senha | Não | Enviar senha não vazia ou cancelar. Limpar em toda saída |
| Conectado | Não | Aguardar primeiro quadro para entrada. Encerrar ou mudar porta |
| `identityRequired(.missing)` | Não | Confirmar em Acesso fora da visita ou consultar Seed estabelecida |
| `identityRequired(.automaticOnly)` | Não | Exibir impressão e confirmar por toque em Identidade fora da visita ou consultar Seed estabelecida |
| `hostKeyMismatch` inicial ou em renegociação | Não | Mostrar divergência e impressão disponível, sair para conferir a identidade. Sem exceção |
| `trustWithdrawn`, `identityReplaced`, `machineRemoved`, `trust(...)` | Não | Voltar à lista e conferir cadastro e registro de identidade |
| `declined` ou `unanswered` | Não | Voltar a Acesso para conferir a identidade. A visita nunca pergunta pela chave |
| `channelRefused` ou `channelEnded` | Não | Conferir o serviço SSH e a permissão de canal, sem inferir recusa da porta |
| `sftpUnavailable` ou `wrongPurpose` | Não | Encerrar a visita e investigar a integração. A rota não abre SFTP |
| `outsideTailnet` | Não | Conferir o endereço da Máquina |
| `vpnOff` | Sim | Abrir Tailscale e voltar |
| `unreachable` | Sim | Conferir nome, rede e Máquina |
| `policyDenied`, `loginRefused`, `unknownLoginUser` | Não | Conferir respectivamente a política, o acesso SSH e o usuário |
| `approvalDenied` ou `approvalExpired` | Sim | Explicar separadamente a recusa ou a expiração. Novo login só por toque |
| `forwardingDenied` | Não | A Máquina não permitiu o encaminhamento pelo SSH. Conferir permissão e oferecer mudar a porta, pois a restrição pode ser só dela |
| `unsupported` | Não | Indicar que o servidor não suporta esse canal |
| `portRefused` | Sim | A Máquina recusou a conexão na porta {porta}. Confira em que endereço e porta a Tela remota aceita conexões. Estar ativa só no endereço do Tailscale não basta. **A Máquina precisa aceitar a conexão nela mesma, em 127.0.0.1.** Oferecer mudar porta |
| `targetConnectFailed` | Sim | Não foi possível acessar a porta {porta} na Máquina. Conferir se a Máquina aceita a conexão nela mesma em 127.0.0.1 ou mudar porta |
| `timeout` | Sim | Explicar prazo esgotado e oferecer conferir ou mudar a porta |
| Porta aceita e fechada antes do primeiro byte RFB, ou perda após aceitar o canal e antes do primeiro `passwordRequired` (`routeLost`, `unreachable` ou `dropped`) | Sim | Conferir se é a porta da Tela remota, se a Máquina aceita a conexão nela mesma em 127.0.0.1 e oferecer mudar a porta. Não afirmar recusa |
| `dropped` com Aprovação interrompida | Sim | A conexão caiu durante a aprovação |
| Queda a partir do primeiro `passwordRequired` (`routeLost` ou `dropped`) ou outra queda do SSH antes do canal | Sim | Informar perda da conexão e consultar a causa retida. Um fim após a senha sem resultado é queda, uma recusa completa é senha incorreta |
| Cancelar antes da primeira imagem, com ou sem enlace, inclusive durante `open` ou com senha pendente | Sim | Conexão cancelada |
| Desconectar depois da primeira imagem | Sim | Desconectado |
| `cancelled` do motor sem ação registrada | Não | Conexão interrompida e Voltar |
| Voltar | Não | Voltar sai sem tela de fim. Preservar a porta durante a visita |
| `alreadyUsed` | Não | Descartar chamada duplicada |
| Senha incorreta (`authenticationFailed`) | Sim | Senha VNC recusada |
| Segundo plano (`background`) | Sim | Tela remota encerrada. Voltar ao app não reabre a conexão |
| Fila de entrada cheia (`inputOverflow`) | Sim | Envio interrompido. Mostrar o aviso da última entrada uma única vez |
| Versão, autenticação ou codificação incompatível, erro de protocolo | Não | Indicar incompatibilidade e oferecer conferir ou mudar a porta |

Limpar senha e imagem em todo fim. Reconectar só por toque.

Os casos de Acesso acima entram somente em `RouteError.access`. A ação de
`trust(...)` cobre os motivos de [TrustError](../../ios/Packages/Machines/Sources/Machines/TrustTypes.swift)
que não receberam uma causa específica em Access. O aviso de uma porta fechada
só vale após aceitar o canal e antes do primeiro `passwordRequired` da tentativa.
A partir desse evento vale a orientação de queda, mesmo sem primeiro quadro. A recusa do canal
tem quatro casos próprios. No [classificador Go](../../ios/Transport/channel.go),
somente o código SSH 2 com igualdade exata a `Connection refused` ou à forma
`dial tcp 127.0.0.1:{porta}: connect: connection refused` com ou sem prefixo
`ssh-monitor: ` indica recusa de porta. Outro texto com código 2 significa falha
no destino. A política pode fechar todo o SSH após o login. Nesse caso aceitar
queda, sem inventar uma proibição.

## Ensaios de liberação

**Obrigatório tanto em T41 como em T42.** Com imagem parada e sem enviar entrada,
derrubar só o servidor VNC. Medir até a visita detectar a perda e limpar a imagem.
Uma sonda Linux com OpenSSH não viu o fim em 5 s até escrever no canal. Se o
quadro continuar congelado como conectado, manter o bloqueio. Repetir com senha
errada e fechamento imediato após a recusa, medindo o intervalo entre resposta e
fim do canal. Exigir `authenticationFailed`, nunca uma queda genérica.

- **T40, Linux.** `TestRouteOpenSSH` usa o `sshd -i` isolado do Transporte, chave
  de host pré-fixada, login por chave descartável da bancada, encaminhamento local
  e PermitOpen exato. O servidor RFB fala primeiro, verifica versão, tipo 2 e o
  vetor de senha sintética usado pelo motor Swift e exige o pedido incremental
  após o primeiro pixel. Repetir com encaminhamento e porta proibidos, servidor
  parado e controles acessíveis somente em outro IPv4 local e em ::1.
  `TestRouteEnd` usa o cliente Go de produção com login `none` no servidor SSH Go
  de teste, força a troca real de chave na renegociação, queda e cancelamento.
  O destino lógico é TCP/22. A bancada o remapeia para porta efêmera em loopback,
  sem tráfego na tailnet. O segundo IPv4 local representa o endereço alternativo.
  A conta do sshd de teste não admite `none`. A bancada Go calcula a resposta DES
  com a senha de teste e confere o pixel do quadro. O motor Swift executa o desafio e decodifica o quadro
  com Access e transporte em memória. Falta a execução conjunta pela ponte gomobile.
- **T41, Tailscale SSH real e aparelhos.** De outro nó autorizado, registrar versões
  e política efetiva sem segredos. Conferir impressão por canal confiável (G4),
  `none`, Aprovação aceita, negada, expirada e interrompida. Com encaminhamento
  permitido e negado, conferir pedido exato, resposta de recusa de porta, senha,
  primeiro quadro e entrada. Provar zero byte antes do enlace, só TCP/22 na rede,
  zero escuta e zero acesso direto mesmo com VNC alcançável. Derrubar SSH, trocar
  identidade e retirar a rede. Conferir limpeza, causas e ausência de reenvio.
- **T42, Mac, iPhone e iPad.** Confirmar servidor SSH e variante, impressão e
  `none`. Conferir Compartilhamento de Tela em 127.0.0.1 na porta escolhida,
  RFB Apple 3.889, tipo 2, senha correta e incorreta, imagem, entrada e encerramento
  no fundo. Repetir com porta fechada, encaminhamento recusado e servidor incompatível.
  Verificar causas, ausência de escuta e zero acesso direto. Incompatibilidade de
  servidor, autenticação ou loopback mantém o bloqueio. Não mudar políticas ou
  serviços do proprietário para obter sucesso.

## Reprodução em Linux

Na raiz, com Swift 6.2 e o ambiente de [Transporte](../../ios/Transport/README.md)
preparado. Os testes usam apenas identidades, senhas e destinos de laboratório.

```sh
for package in Access PrivateRoute RemoteScreen; do
    swift test -j 2 --package-path "ios/Packages/$package" -Xswiftc -warnings-as-errors
done
bash contracts/PrivateRoute/check-client.sh
python3 contracts/PrivateRoute/mutations.py constructor
python3 contracts/PrivateRoute/mutations.py liveLoser failedClose switchPassword staleScreen finishedSwitch openCancel ownerAction
python3 contracts/PrivateRoute/mutations.py backgroundApproval approved approvalDrop approvedLoss approvedRefusal outsideApproval connectExit openExit discardSwitch keepPort
python3 contracts/PrivateRoute/mutations.py addressQueue winner lateExpiry finishEOF refusedDrop
python3 contracts/PrivateRoute/mutations.py ownerPassword retryCancel returnLink scene
(cd ios/Transport && bash prepare.sh && go test -race -run 'Test(Route|LoopbackOnly|ForwardingRefusals|OpenSSHForwarding)' .)
python3 contracts/PrivateRoute/mutations.py close tcp retain session15 queued doubleClose borrow
python3 contracts/PrivateRoute/mutations.py rearm origins release beforeChannel abandon expire readCancel
python3 contracts/PrivateRoute/mutations.py withdrawn lastCause exception inverted lateAlarm linkCause
python3 contracts/PrivateRoute/mutations.py handoff handoffLate
python3 contracts/PrivateRoute/mutations.py lastDial earlyNews earlyCancel lateKey leftObserver
python3 contracts/PrivateRoute/mutations.py io preserve inquiry
python3 contracts/PrivateRoute/mutations.py lateDial expiredFirst lateStart knownDrop overAnswer staleAnswer overQuestion overPin
python3 contracts/PrivateRoute/mutations.py pinFirst seedQuestion seedPin seedAutomatic seedOpen lateAnswer busyMismatch cancelledMismatch
python3 contracts/PrivateRoute/mutations.py lateBanner lateCommand latePublication publicationFirst publishedInTime lateHandOver lateRouteLimit
python3 contracts/PrivateRoute/mutations.py port origin attempt destination reason loss late deadline
python3 contracts/PrivateRoute/mutations.py rekey consumer approval padding retained missingRelease secondRelease
python3 contracts/PrivateRoute/mutations.py backpressure password eof refusedDrop emptyResult owner next drainReply priority
python3 contracts/PrivateRoute/mutations.py loopback ssh text
```

O verificador de mutações compila uma cópia temporária dos pacotes Swift e ativa um
defeito por processo. No Go usa sobreposição dos arquivos de produção. Exige o teste
verde antes e depois e a falha do teste escolhido com o defeito ativo.

| Critério | Prova |
| --- | --- |
| 1 e 2 | `decimalPortBeforeDNS`, `confirmedBlobBeforeAuthentication` |
| 3 e 4 | `TestRouteOpenSSH`, `TestLoopbackOnly`, `TestForwardingRefusals`, `causesRemainDistinct` |
| 5 | `aRekeyOutranksADropThroughoutTheVisit`, `retainedLossBeforeTheMotorHasOneTerminalCause` |
| 6 | `lossRetainedBehindGreetingAndQueuedWrites`, `closingTheVisitReleasesSSHOnce`, `unreadPaddingCannotHideChannelLossDuringPassword` |
| 6, ordem e retenção | `failedReadAndWriteAlreadyHaveACause`, `closingCannotEraseOrReplaceTheFirstLoss`, `lossInquiryDoesNotWaitForSSHRelease` |
| 7 | `eachScreenDialHasFifteenSeconds`, `deadlineEndsEvenABlockedChannelOrUnclaimedLink`, `oneNetworkBudgetAcrossApprovalChannelAndPassword` |
| 8 | `cancelDialAndLateChannelCannotAffectRetry` |
| 9 | `visitBindsPortMachineAndAttemptOnce`, `check-client.sh`, segundo consumidor em `aRekeyOutranksADropThroughoutTheVisit` |
| 10 | `TestRouteOpenSSH`, `TestRouteEnd`, diálogo separado no motor Swift |
| 11 e 12 | `check-client.sh` no CI inspeciona o app quando presente e avisa quando falta `ios/project.yml`. Revisão deste contrato |
| P1 | `blockedIOCannotKeepAnAbandonedLoginAlive`, `anUnclaimedLinkReleasesAllWatchers` |
| P2-1 e P2-2 | `refusedPasswordFollowedByEOF`, `refusedPasswordFollowedByADrop`, `eofWithoutAPasswordResultIsALoss`, `cancellationAndDeadlineKeepTheirOriginInEveryPhase`, `releaseAfterDeadlineKeepsTheOriginalFailure`, `rekeyBeforeChannelConfirmationOutranksTheAlarm` |
| Junção com o motor | `retainedVisitReasonsOnlyExplainGenericFailures`, `aQueuedResponseCanBeRevokedBeforeItsTurn`, `rejectionPrecedesBlockedSSHRelease` e [RL1 a RL8](../RemoteScreen/README.md) |
| Uma só causa | `theFirstCauseStaysExceptForAnotherKey` (os 42 pares ordenados em três fases), `theLinkKeepsItsFirstCauseUntilTheHandoff`, `cancellingAndWithdrawingAtOnceNeverBlocks` |
| Causa desde que acontece | `theLastFailedDialIsTheCauseBeforeTheDialsClose`, `whatEndsALoginBeforeItBeginsKeepsItsOrder`, `aKeyAfterTheLimitIsNeverAskedAbout`, em Access |
| Conferência antes de cada efeito | `aTapAfterTheEndSavesNothing`, `aTapAfterTheEndDoesNotAnswerForAnotherWindow`, `anAnswerAfterTheQuestionPassedOnIsNobodys`, `anEndWhileMachinesIsBusyChangesNothing`, `anotherKeyOutranksALateLimitWithABusyStore`, `aLateAnswerOfTheSeedPublishesNothing`, `anExpiredDialIsTheCauseBeforeItCloses`, `aLateLimitOfTheRouteAcceptsNoKeyAndLogsNobodyIn`, em Access |
| Entrega ao motor | `theHandoffIsWhereTheMotorBeginsToDecide`, `everyPairOfCausesWithTheScreenOpen` |
| P2-3 | `abandoningTheVisitClosesSSH`, `cancellingTheEventConsumerClosesSSH` |
| P2-5 | `aLargeFrameResumesTheReaderAfterThePassword`, `approvalRestartsDeadlineBeforeTheChannelOpens`, `onlyScreenDialsExpireAtFifteenSeconds` |
| P3-1 e P3-2 | `expiredDialDoesNotBlockCancellationOfTheNext`, `cancellingAReadReleasesTheStream` |
