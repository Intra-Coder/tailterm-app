# Tela remota · RFB em memória

Fatia de alto risco. Todos os IDs abaixo continuam com aceite pendente.
Os testes reproduzem as conversas de `core/src/test/kotlin/tech/intrador/tailterm/vnc`
com uma Máquina simulada. Não há rede, arquivo, sincronização da área de transferência ou UI no motor.

## Fronteira de integração

Produção bloqueada até as provas de R17–R20, inclusive T40–T42.
O adaptador interno de `RemoteScreen.open` consome uma única vez o `VerifiedLink` de
[PrivateRoute](../PrivateRoute/README.md), da Máquina e da tentativa sobre o canal
SSH dedicado para 127.0.0.1 na Máquina. Recebe a perda retida desde a abertura e o
prazo restante, conecta a vigilância e inicia o motor. A interface interna `RFBLink` recebe um fluxo já aberto. A implementação deve
ler até o limite pedido (vazio significa EOF), escrever a mensagem inteira sem
reter o buffer, recusar escritas após invalidação e interromper leituras e
escritas bloqueadas em `close()`. O callback `lost(RouteAttempt, RouteError)`
invalida o enlace na origem e chama `linkLost(_:)` no ator daquela tentativa.
A origem registra `loss` antes de liberar leitura ou escrita e conserva o
valor após fechar. A consulta deve devolver o estado retido sem esperar por
rede nem por `close()`. Antes de publicar o fim, o ator consulta esse
registro e resolve a primeira causa na seguinte ordem.

1. `hostKeyMismatch` conhecido prevalece sobre qualquer outra causa, inclusive
   antes de iniciar ou quando o aviso chega ao ator durante a consulta de
   `loss` e a resposta dessa consulta já está desatualizada. Não oferece
   Reconectar.
2. Uma perda retida (`routeLost`, `identityReplaced`, `machineRemoved`,
   `timeout` ou `cancelled`) só substitui uma falha genérica de leitura ou
   escrita (`dropped`) ou o fim do fluxo antes do primeiro byte (`unreachable`).
   Vale mesmo quando `linkLost` ainda não chegou ao ator. Máquina removida ou
   identidade substituída não oferece Reconectar.
3. Nos demais casos vale o primeiro motivo aceito pelo ator. A perda de
   rota não substitui saída voluntária, fundo, erro de protocolo, senha
   recusada, cancelamento, prazo esgotado ou excesso de entrada. Sem perda
   registrada continuam valendo `dropped` e `unreachable` conforme o fluxo.

Estas regras e RL1 a RL8 começam quando `RemoteScreen.open` anexa o fluxo ao
motor. Uma perda registrada antes desse instante é a primeira causa da
tentativa: o motor a recebe ao nascer e nenhuma causa própria a substitui,
salvo a divergência. Antes da entrega vale [Uma só causa](../PrivateRoute/README.md#uma-só-causa).

Nenhum aviso após a publicação altera ou repete o evento final.
O motor revoga pixels, apaga os buffers, acorda produtores e publica um
único `closed` **antes** de chamar `link.close()`. A tarefa de fechamento
ainda pode estar suspensa quando o consumidor receber o fim. O segundo
`start()` no mesmo ator é ignorado. Não existe inicializador público nem discagem.
Abertura de canal e classificação de recusa de porta por código e lista fechada
pertencem a PrivateRoute/Access. Um erro textual do fluxo já aberto só indica queda.

A tentativa mantém um consumidor de `next()` até `closed`. Depois recebe
`nil`. Uma tarefa cancelada também recebe `nil` ao abandonar sua espera,
sem consumir o evento. No motor em memória, a tarefa que iniciou o motor
continua como dona e o substituto pode começar imediatamente. Na visita
aberta por `RemoteScreen.open`, o consumidor é dono da visita. Cancelar sua
espera encerra o SSH. Descartar a visita só garante o fechamento do SSH
sem tarefa suspensa em `next()` ou na admissão. O aviso
de disponibilidade apenas acorda as tarefas. O evento, inclusive
`passwordRequired`, continua na fila até um consumidor ativo retirá-lo.
A cena, e não a vista, mantém uma única tarefa de `next()` até `closed`. Uma
tarefa ligada à vista, como `.task`, terminaria com ela ao girar ou recriar a
janela e derrubaria a visita como `cancelled`, até com a senha pendente.
A cena conserva o estado já retirado, inclusive o pedido de senha com o campo
novamente vazio. É também dona da mesma [`ControlAttempt`](../RemoteControl/README.md)
desde o primeiro quadro até `closed`, mesmo em janela dividida.

Ao destruir a janela, a cena deve encerrar explicitamente a visita, mesmo
sem Voltar. Cancelar a conexão em curso ou chamar `leave` no Controle
(`screen.close()` antes do primeiro quadro) e concluir o laço de eventos.
O pacote não recebe o evento de destruição. Uma tarefa suspensa em `next()`
ou na admissão pode reter a visita e impedir que `deinit` cancele o SSH.
Recriar apenas a vista mantém a visita.

Os diagnósticos de `RemoteScreen` ocultam o motor, a senha e a fila de teclas
em descrição, depuração, reflexão e `dump`.

A UI só deve aceitar senha não vazia em `passwordRequired`, entregar suas unidades
UTF-16 mutáveis a `SecretBuffer` e limpar o campo em todas as saídas. O pacote
zera o vetor recebido, a chave de oito bytes, o desafio montado e a resposta.
O desafio de rede não é secreto. Os fragmentos de leitura e cópias do
chamador, sistema, transporte e provedor de DES ficam fora dessa garantia.
O adaptador implementa `writeResponse` separadamente. Enquanto espera espaço
conserva apenas o objeto revogável. Só quando pronto usa `withBytes` para
entregar os bytes em uma operação síncrona curta, sem bloquear, reter o
ponteiro ou guardar uma cópia. O fim revoga essa leitura mesmo com escrita
e fechamento suspensos. O adaptador da rota só preenche o pacote de 16 bytes
na vez do escritor de Access, depois de conferir a validade do canal. O
empréstimo termina antes de chamar a escrita bloqueante. Uma entrega já
feita ao transporte não é reversível. Uma recusa completa já entregue pelo
servidor prevalece sobre EOF ou queda genérica logo a seguir. Sem resultado
completo, a queda continua valendo.
O relatório de arquitetura abrevia a regra como Latin-1. Como em `VncAuth.kt`,
vale o byte baixo de cada uma das primeiras oito unidades UTF-16, incluindo
pares substitutos. O vetor vazio testa a primitiva, mas não libera envio.

`connected` indica inicialização completa. A tela ainda precisa esperar o
primeiro `frame` para mapear toques. `RemoteInput` só representa as mensagens
de protocolo. Os pixels são `0xFFRRGGBB` em ordem de linhas. O consumidor
deve soltar quadros antigos. Em qualquer fim o motor descarta o quadro interno e
o pendente, retira o acesso aos pixels do último `ScreenFrame` entregue e
deixa apenas o evento final. Ao recebê-lo, a vista deve liberar suas próprias
cópias. No fundo real, chamar `background()`. No limite são 32 MiB por matriz, até 64 MiB
para o quadro em edição e o pendente, mais 32 MiB do quadro exibido.
Esta é uma conta de pixels, não uma medição no aparelho.

## Ações depois de `closed`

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

Seguir a [limpeza da visita](../PrivateRoute/README.md#uma-visita), inclusive
a espera pela liberação do SSH. Uma divergência tardia muda a apresentação
da cena sem gerar outro evento terminal.

`ScreenEnd.canRetry` permite oferecer nova tentativa por ação da pessoa.
No Android, [RemoteScreen.kt](../../app/src/main/kotlin/tech/intrador/tailterm/remote/RemoteScreen.kt)
usa `retryable` e escolhe `remote_reconnect` para `ClosedByOwner`, inclusive
no fundo. No iOS vale a mesma oferta de **Reconectar** e **Voltar** após
Desconectar. Registrar na cena qual ação iniciou a saída, pois ambas podem
produzir `closedByOwner`. **Voltar** encerra e sai sem tela de fim e sem aviso
de entrada, mesmo se houver perda. **Desconectar** mantém a tela de fim.

- Antes da entrega do enlace, **Cancelar** cancela a tarefa de `connect`.
  Registrar a ação na cena antes de cancelar. Se `connect` retornar um enlace
  nesse intervalo, fechá-lo sem abrir o motor. Pode não haver `closed`.
  Mostrar “Conexão cancelada” pela ação registrada, sem esperar esse evento,
  preservando a precedência das causas da rota. Oferecer Reconectar com a
  porta da visita e Voltar.
- Durante `RemoteScreen.open`, registrar a ação antes de cancelar a abertura.
  Receber o motor e consumir os eventos em tarefa separada da cena.
  Se a pessoa tocou em Cancelar, um `closed(.cancelled)` posterior do motor
  não troca a tela: continuam “Conexão cancelada”, Reconectar e Voltar.
  Divergência de chave e causa anterior ainda prevalecem. O `cancelled` sem
  ação registrada mostra “Conexão interrompida” e Voltar.
- Com o motor aberto e antes da primeira imagem, Cancelar chama `screen.close()`
  e segundo plano chama `screen.background()`. Depois da primeira imagem,
  usar `leave` e `background` no Controle, respectivamente. O evento
  `connected` ainda não é a primeira imagem. A tabela trata o cancelamento
  do motor sem ação registrada.

| Fim | Pode repetir |
| --- | --- |
| `closedByOwner`, `background`, `inputOverflow` | Sim |
| `dropped`, `routeLost`, `unreachable`, `timeout`, `authenticationFailed` | Sim |
| `hostKeyMismatch`, `identityReplaced`, `machineRemoved`, `cancelled` | Não |
| `unsupportedVersion`, `unauthenticatedRefused`, `unsupportedAuthentication`, `unsupportedEncoding`, `protocolError` | Não |

### Aprovação e segundo plano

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

Fora da exceção acima, após a abertura do canal e antes do primeiro pedido de senha, orientar a conferir a porta se a conexão
fechar. A partir do pedido, queda oferece Reconectar e Voltar. Só em
`routeLost` consultar a VPN e, se desligada, oferecer a ação do Tailscale.
Recusa completa da senha mantém a orientação de senha recusada. Em todo fim,
retirar a imagem e fechar o campo vazio. Divergência oferece Fechar, troca
pela pessoa e remoção oferecem Voltar.

### Textos dos fins

Em todo fim que permite repetir, oferecer **Reconectar** e **Voltar**.
Substituir {máquina} pelo nome da Máquina.

| Estado | Título | Texto | Ações |
|---|---|---|---|
| Identidade trocada | **A identidade de {máquina} mudou** | A Tela remota foi encerrada. Pode ser outra máquina no lugar dela. | **Fechar** |
| Conexão caiu | **Conexão caiu** | A Tela remota de {máquina} foi encerrada. | **Reconectar** / **Voltar** |
| Cancelou antes da primeira imagem | **Conexão cancelada** | A Tela remota de {máquina} não foi aberta. | **Reconectar** / **Voltar** |
| Encerrou depois da primeira imagem | **Desconectado** | Você encerrou a Tela remota de {máquina}. | **Reconectar** / **Voltar** |
| Cancelada pelo motor, sem ação da pessoa | **Conexão interrompida** | A Tela remota de {máquina} foi encerrada. | **Voltar** |
| Senha recusada | **Senha VNC recusada** | {máquina} não aceitou a senha. Confira e digite de novo ao reconectar. | **Reconectar** / **Voltar** |
| App em segundo plano | **Tela remota encerrada** | A Tela remota de {máquina} foi encerrada quando o app foi para segundo plano. | **Reconectar** / **Voltar** |
| Fila de entrada cheia | **Envio interrompido** | A conexão com {máquina} não acompanhou os comandos e foi encerrada. | **Reconectar** / **Voltar** |
| Identidade substituída por você | **A identidade de {máquina} foi trocada** | A Tela remota foi encerrada. Volte à lista e abra de novo para usar a nova identidade. | **Voltar** |
| Máquina removida | **{máquina} foi removida** | A Tela remota foi encerrada. | **Voltar** |
| Queda durante a Aprovação | **A conexão caiu durante a aprovação** | O aparelho pode interromper o Tailterm quando você abre outro app. Conecte de novo e, se pegar um código em outro app, volte logo. Talvez seja preciso aprovar outra vez. | **Reconectar** / **Voltar** |

Depois da mensagem, se houve `inputOverflow` ou se [o Controle](../RemoteControl/README.md)
indicar `lastInputMayNotHaveReachedMachine`, acrescentar uma única vez, mesmo
quando ambos se aplicam: “Parte da última entrada pode não ter chegado a {máquina}. Confira antes de repetir.”
Nunca mostrar a entrada nem repeti-la automaticamente.

## Admissão de entrada com espera

`await screen.admit(batch)` recebe os valores `RemoteInput` de um evento. Cada
chamada aguarda a admissão de todo o seu lote. Se o escritor estiver lento,
a chamada fica suspensa na primeira transição que não cabe. O escritor utiliza
a vaga liberada para atender o primeiro lote em espera antes de ceder o ator.
A ordem é a de chegada ao ator. Só há um escritor e até 256 entradas na fila
RFB. Os lotes suspensos conservam seus próprios dados até a admissão ou o fim.
A tela usa [ControlAttempt](../RemoteControl/README.md). O emissor da tentativa
espera a admissão e mantém a ordem. Os callbacks locais continuam atendidos.
A rotação não cancela esse emissor. Não registrar nem persistir lotes.

`true` indica que o motor terminou de tratar o lote pelas regras de entrada.
Movimentos ainda podem ser combinados ou descartados, e posições inválidas
continuam ignoradas. Não é confirmação de escrita nem de recepção pela Máquina.
`false` indica que não há tentativa ativa ou que o envio não se completou.
Não reenviar o lote. Parte dele pode ter sido escrita. Cancelar a tarefa de admissão, inclusive já cancelada na entrada ou
durante a entrega da confirmação, pode encerrar a tentativa como `cancelled`.
Cancelar enquanto espera espaço sempre encerra a tentativa sem Reconectar para não continuar após uma
pressão sem soltura. Qualquer fim descarta o restante e libera todos os
produtores em espera. Para a última soltura antes de sair ou ir ao fundo,
`admit(batch, waitForSpace: false)` só aceita o lote se puder admiti-lo por
inteiro de imediato, sem ultrapassar outra chamada. Nunca adiar o fechamento
para esperar a escrita.

O método original `send` permanece imediato. Continua encerrando por
`inputOverflow` quando não há como acomodar uma transição sem perder outra.
Usar a mesma via com espera para toda a entrada de Controle. Não misturar
produtores de `send` com os de `admit` na mesma tentativa. Os testes originais
`coalescesOnlyConsecutiveMoves`, `evictsMotionForKeyAndButtonRelease` e
`saturationAndLossAbortBlockedWrites` conferem a junção de movimentos, a
preferência por transições e o excesso com as 256 vagas ocupadas em `send`.

`admissionIsFIFOAcrossBatches`, `terminationWakesEveryAdmission` e
`admissionNeedsConnectionAndRetainsMotionPolicy` exercitam essa fronteira.
Os dois primeiros ordenam as chamadas no próprio ator com `Task.immediate`
no Linux e nos SDKs Apple 26.

## Provas da segunda rodada

| Condição | Teste Linux |
| --- | --- |
| RL1 · Perda antes de erro ou EOF, no início e depois de exibir uma imagem | `retainedRouteLossBeforeReadFailure` |
| RL2 · Perda antes de falhar a escrita da resposta de senha ou da entrada conectada | `retainedRouteLossBeforeWriteFailure` |
| RL3 · Causas próprias preservadas com perda já registrada ou durante o fechamento | `retainedRouteLossKeepsSpecificEnds`, `lateRouteLossKeepsFirstCause` |
| RL4 · Divergência conhecida prevalece e impede repetir | `retainedMismatchOverridesOtherEnds`, `mismatchReportedBeforePublicationWins`, `mismatchTakesPrecedenceAndCannotRetry` |
| RL5 · Avisos posteriores à publicação não trocam nem repetem o fim | `delayedLossCannotReplaceOrRepeatEnd` |
| RL6 · Consumidor recebe a perda de rota com fechamento bloqueado | `terminalPrecedesStalledClose` |
| RL7 · Erro ou EOF sem perda registrada | `readFailureWithoutRetainedLoss` |
| RL8 · Ignorar a rota, tratar só queda genérica, adotar qualquer perda ou fechar antes de publicar | [Mutações isoladas](mutations.py) |
| Identidade substituída, Máquina removida, prazo e cancelamento retidos | `retainedVisitReasonsOnlyExplainGenericFailures` |
| Todos os pares de causas com a tela aberta, em cada fase | `everyPairOfCausesWithTheScreenOpen` |
| Entrega do enlace, com a perda antes e depois | `theHandoffIsWhereTheMotorBeginsToDecide` |
| Recusa com perda de SSH e fechamento preso | `rejectionPrecedesBlockedSSHRelease` |
| Espera cancelada, consumidor recriado e senha | `cancelledWaitLeavesPasswordForReplacement` |
| Fim independente do fechamento e limpeza com escrita parada | `terminalPrecedesStalledClose`, `authenticationWipesBeforeTransportReturns` |
| Relógio de produção sem tráfego | `productionDeadlineInterruptsBlockedRead` |
| Último pixel Raw ou cabeçalho de atualização vazia após o fim | `readCompletingAfterCloseCannotPublishPixels` |

As provas de precedência usam barreiras no enlace simulado. Ele registra a
perda antes de liberar uma operação por vez, inclusive quando já há bytes ou
EOF para entregar. Na escrita conectada a leitura continua presa até fechar.
Em RL6 o consumidor consulta a fila assim que o enlace entra em `close()`,
antes de permitir o retorno. Nenhuma dessas provas depende de atraso real.

Rodar `python3 contracts/RemoteScreen/mutations.py RemoteScreen RemoteControl`
na raiz. O roteiro usa cópias temporárias, exige as suítes verdes antes e
depois e confere a falha do teste escolhido para cada defeito isolado.
Erro de compilação ou prazo esgotado não conta como detecção. A prova de
limpeza só recebe a categoria e o resultado da comparação com zero.
Faltam no Mac CommonCrypto, o adaptador real e o fechamento do canal
sob carga. No aparelho verificar ciclo de cena, descarte de cópias e
miniaturas, troca de consumidor e apresentação única da senha.

## Mapa de aceite

S1 pede capturas dos estados e dos motivos de encerramento. S6 pede que a senha
não reapareça após falha, rotação, saída ou segundo plano, inclusive na miniatura.
T31 cobre a parte do prazo e da perda após a abertura, T32 a autenticação e
T33 os limites, quadros e fila.

| ID | Design | Testes no Linux | Falta em Mac ou aparelho |
| --- | --- | --- | --- |
| P-152 | S1 | `versionsAndSecurityStyles`, `refusesOtherSecurityAndMalformedVersions` | Negociação com Compartilhamento de Tela autorizado e avisos sem repetir. |
| P-153 | S1 | `refusesOtherSecurityAndMalformedVersions`, `versionsAndSecurityStyles` | Confirmar oferta do tipo 2 e títulos de recusa. |
| P-154 | S1, S6 | `passwordOnlyOnceAfterFullChallenge`, `oneTerminalEventPerAttempt` | Campo mascarado, rotação, saída, fundo, restauração e miniaturas. |
| P-155 | S6 | `challengeVectors`, `publishedDESBlocks` | Executar os mesmos vetores no SDK Apple, inspecionar memória e logs. |
| P-156 | S1, S6 | `passwordOnlyOnceAfterFullChallenge`, `inputRequiresCompleteInitialization` | Recusa e repetição com campo novo. |
| P-157 | S1 | `kotlinFramesAndClientSetup`, `copyOverlapsBothAxes`, `rawChunkAcrossRows` | Confirmar Raw e CopyRect no Mac e cores em iPhone e iPad. |
| P-158 | S1 | `serverInitLimits`, `rectangleLimitsAndAtomicUpdates`, `everyTruncationIsTerminal`, `seededMalformedStreams` | Erros visíveis e pressão de memória. |
| P-159 | S1 | `discardBellAndBoundedCutText` | Conferir isolamento da área de transferência no app integrado. |
| P-160 | S1 | `onlyLatestCompleteFramePending`, `kotlinFramesAndClientSetup` | Medir RAM, cópias do desenho e descarte na perda real. |
| P-161 | S1 | `inputRequiresCompleteInitialization`, `kotlinFramesAndClientSetup` | Aviso até a primeira imagem, teclado, desconexão e VoiceOver. |

A segunda parte dos critérios finais acrescenta `mismatchTakesPrecedenceAndCannotRetry`
(antes de iniciar, durante a senha e com imagem), `transportTextCannotClassifyPortOrPolicy`,
`onlyLatestCompleteFramePending` (sentinela e quadro pendente) e
`lateSubmissionCannotAnswerAnotherMachine`. A comprovação da causa SSH real e
da limpeza da imagem renderizada continua pendente.

Transversais a T31–T33, `expiredBudgetNeverStartsRFB`, `remainingBudgetPausesOnlyForPassword`,
`deadlineInterruptsReadAndWrite`, `lossBeforeStartPreventsVersionReply` e
`oneTerminalEventPerAttempt` exercitam o relógio e o encerramento.
`coalescesOnlyConsecutiveMoves`, `evictsMotionForKeyAndButtonRelease` e
`saturationAndLossAbortBlockedWrites` bloqueiam o escritor. A rota SSH está em
[PrivateRoute](../PrivateRoute/README.md) e a entrada em
[RemoteControl](../RemoteControl/README.md). O app segue sem acesso à rota
até T41 e T42.

## DES e reprodução

A autenticação VNC clássica usa DES em ECB sem preenchimento em dois blocos.
Isso não cifra a tela. A única chamada fica atrás de `CVNC`, sem copiar código
de terceiros nem baixar dependências.

- Linux usa a [API EVP de libcrypto](https://docs.openssl.org/3.0/man3/EVP_des_cbc/)
  do OpenSSL 3, [Apache-2.0](https://github.com/openssl/openssl/blob/openssl-3.0/LICENSE.txt).
  Liga diretamente a `libcrypto.so.3`. Sem cabeçalhos de desenvolvimento usa
  declarações de tipos opacos da mesma ABI. `EVP_des_ede_ecb` com as duas chaves
  iguais produz DES simples e dispensa carregar o provedor legado. A chave
  repetida e os blocos temporários são limpos após a chamada.
- iOS usa [CCCrypt de CommonCrypto](https://github.com/apple-oss-distributions/CommonCrypto/blob/main/include/CommonCryptor.h)
  do sistema. O cabeçalho publicado indica Apple Public Source License 2.0.
  Compilação e execução no SDK Apple continuam pendentes.
- [Vetores DES publicados](https://github.com/golang/go/blob/go1.23.0/src/crypto/des/des_test.go)
  de chave zero, blocos zero e FF. Os demais resultados vêm de
  `FakeVncServer.kt`, `VncSessionTest.kt` e, para os dois casos Unicode
  adicionais, de `openssl enc -des-ecb -nopad -provider legacy` com o desafio
  de 00 a 0f e chaves sintéticas 8246c60000000000 e bc00000000000000.

```sh
swift test -j 2 --package-path ios/Packages/RemoteScreen \
  -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```
