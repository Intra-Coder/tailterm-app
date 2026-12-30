# Universal app shell

## Telas de Máquinas

Fatia Base de alto risco. Todos os IDs continuam com aceite pendente.
O app oferece cadastro, opções e ajustes locais. As duas variantes iniciam sem
rede. A fonte de produção retorna indisponibilidade de transporte. Sem uma
consulta possível não há gesto de atualizar ou botão de repetição da rede.
Tentar de novo relê uma preferência após falha local.

Tocar na linha abre a página da conexão, descrita em [Conexão](#conexão). O botão ⋯
e o menu de contexto abrem Opções. Não há consulta real, Sessão, Arquivos
nem Tela remota. Tirar da lista manual e Remover ficam em Opções, conforme
[Machines](../Machines/README.md#homônimas-retirar-e-remover-na-tela).
O cache serve à apresentação da lista. Não autoriza conexão.
A lista de Recentes só muda ao abrir uma Sessão, nunca ao abrir Opções.

### Composição e persistência

Uma tarefa do processo cria `MachineList.shared` e `KeyPreferences`. Cada
janela assina `states()` e mantém seu próprio `MachineBrowser`, navegação e
rascunhos. A fase vem da assinatura. Puxar e repetir usam `refreshIfIdle()`.
A cena mantém a folha acima dos dois arranjos de navegação. O teclado não
altera as medidas passadas a WorkspaceLayout. Só a lista, as teclas e o
formulário precisam responder ao espaço disponível.

As Máquinas adicionadas, o cache e a confiança ficam cifrados em
[`DeviceStorage`](../Machines/README.md#composição-de-produção-no-aparelho--p-013-p-019-p-043-p-044-p-126-a-p-128).
O adaptador do app grava cada outra preferência em um arquivo próprio em Application
Support. No iOS prepara o novo arquivo ao lado do anterior, com proteção completa
e exclusão de backup no arquivo e na pasta, e publica com rename. O formato do
cache é privado de Machines. Uma falha de leitura nunca autoriza substituição.
Se a leitura completa revelar dano, o editor oferece começar de novo. A lista
de consultas começa vazia. A troca só ocorre em Salvar → Substituir e exige
os mesmos bytes sob o ator que serializa as escritas. Nas opções, substituir
afeta todas as Máquinas. Nas teclas, o aviso acompanha o padrão recuperado. Uma nova gravação de outra janela
invalida a autorização. Cache e Recentes são refeitos pelo uso. Nada disso
redefine confiança.

`testProtectedReplacementExcludesDirectoryAndFileBeforePublication` confere o
pedido de proteção completa e a exclusão de backup antes da troca. O simulador
também relê a marca de exclusão na pasta e no arquivo publicado. A proteção
efetiva com o aparelho bloqueado e o resultado de um backup real exigem aparelho.
`testRejectedOptionsKeepTheDraft` e `testSeedRepairConflictKeepsDraftOrOpensCurrentList`
cobrem a falha e o conflito nas folhas com dados de exemplo em Debug.

`ProtectionNotice` ocupa o lugar da lista quando o armazenamento ou a confiança não
podem ser usados: um problema por vez, sem a lista que ninguém verificou, com as Máquinas
adicionadas à vista e sem adicionar outras. Só o dano comprovado oferece Redefinir
confiança. `AddedNotice` fica abaixo dele. As frases da confirmação saem de
`ResetQuestion.message`, que nunca promete manter o que já não pode ser lido. A lista
adicionada à mão tem uma única recuperação, `addManual(_:confirm:)`, descrita em
[Machines](../Machines/README.md#ordem-escopo-e-textos-para-a-tela). As faixas de rascunhos
(19.4) entram com o Editor.

V1–V3 seguem a ordem de [Machines](../Machines/README.md). O sucesso fecha
a folha inteira mesmo com a consulta pendente. Se falhar, o texto original
continua no campo. V4–V8 conservam as faixas independentes e a idade da lista
anterior. V9–V10 aplicam o nome pendente válido em uma cópia antes de salvar,
inclusive sem tocar Adicionar. No Android o campo pendente não entra na
gravação. Um nome inválido ou duplicado mantém o foco e o motivo junto ao
campo. Erros não repetem identificadores privados. O gesto de fechar fica
bloqueado com alterações. Voltar ou Cancelar e Esc oferecem descarte.

### Cobertura de telas e preferências

| ID | Design | Teste ou captura | Limite a conferir |
| --- | --- | --- | --- |
| P-002, P-004 | A1, F1 | `testNavigationAndAppearance`, `testMachinePreferencesSurviveRelaunch` | Mac para aparência e textos. Aparelho para ícone, início e idioma do sistema |
| P-005, P-010 | A1 | `testListStatesAndRecovery`, build Release | `testDebugHasItsOwnAppContainer` verifica o sufixo .teste e o nome Tailterm teste. Instalação lado a lado e permissões de rede no aparelho |
| P-008 | A2–A6 | `testFontAndColumnsAtDesignWidths`, `testCompactBackKeepsOrigin`, `testDesignWidths`, `testResizeWhileSearching` | Janela do sistema, rolagem, foco e gesto de voltar no aparelho. A5 depende de PTY |
| P-011, P-012 | A4, F2, F3 | `testMachinePreferencesSurviveRelaunch`, `moveActionsFollowTheFullListAndStopAtEnds` | Arraste contínuo, resposta tátil, Escape e ações faladas no iPad |
| P-013, P-014, P-015 | S1, V1–V8 | `testListStatesAndRecovery`, `testPrivateFilesRoundTripAndRefuseStaleRecovery`, `fixtureAndFallback`, `savingSeedsReturnsWhileQueryNeverAnswers` | Transporte, VPN e validação da resposta real fora da fatia |
| P-016, P-017, P-018 | S1, F1, F3 | `testListStatesAndRecovery`, `minuteBoundaryPublishesWithoutAnotherAction`, `unreadableSeedsNeverUseDefaultsAndRetryReadsAgain` | Voz, retorno do fundo e relógio real no aparelho |
| P-020, P-021, P-024, P-026 | A1, A6, S1, F1–F3 | `testListStatesAndRecovery`, `testResizeWhileSearching`, `searchAndGroupsAreLocalToEachWindow`, `testMachinePreferencesSurviveRelaunch` | Clique secundário, ponteiro e VoiceOver no aparelho. Destinos além de Opções aguardam integração |
| P-030, P-031, P-032, P-034 | A4, F2, S1 | `testMachinePreferencesSurviveRelaunch`, `testPrivateFilesRoundTripAndRefuseStaleRecovery`, `optionsFollowNameAndRetainFailedDraft` | Copiar, duas janelas físicas e próxima Sessão |
| P-037, P-038 | S1, F3, V1–V10 | `testMachinePreferencesSurviveRelaunch`, `testListStatesAndRecovery`, `testInvalidSeedsAreNotMissingAndReadErrorsAreNotDamage`, `testPrivateFilesRoundTripAndRefuseStaleRecovery` | Voz, foco e edição simultânea em janelas no aparelho |
| P-085, P-086 | B4, B7, F3 | `defaultRowAndMovedArrows`, `modifiersToggleIndependentlyAndApplyOnce`, captura da amostra | Só a amostra e a preferência de teclado físico estão no app. Teclas ativas, Colar, travas e cursor dependem do terminal e do aparelho |
| P-087, P-088 | F1, F2, S1 | `testKeyPreferencesAndInvalidData`, `testMachinePreferencesSurviveRelaunch`, `lastVisibleChoiceIsLocked` | Reordenação com VoiceOver e faixa aplicada a Sessões reais |

No Mac, `testLargestTextAndDarkForms` captura a lista e as quatro folhas
no tamanho accessibility5 e mede o título de cada uma. No iPhone, verifica também
se o fim dos erros de cadastro e de consulta fica acima do teclado, com
texto padrão e máximo.
A auditoria de rótulos, alvos e contraste roda na lista cheia. Para cada
estimativa de contraste insuficiente em texto, `auditList` mede os pixels
do mesmo elemento no simulador em sRGB linear, excluindo o campo de busca. Compara os percentis 1 e 99
de luminância e exige 4,5 para 1. Registra apenas as medidas e a razão.
Sem amostra ou com contraste abaixo do limite, a auditoria falha. Os demais
achados do Xcode falham diretamente.

As provas de lógica ficam em [Machines](../Machines/README.md) e
[KeySettings](../KeySettings/README.md). Os testes hospedados e de interface
exigem Xcode. Para reproduzir os dados fictícios em Debug, use
`-sample-machines` e, só para limpar a pasta do exemplo, `-reset-sample`.
`-sample-workspace` mantém os destinos sintéticos do teste de navegação.
Nenhum desses argumentos ativa exemplos em Release. O identificador de Debug
do projeto termina em `.teste`. O script `ios/Scripts/install.sh` instala apenas
Debug, com o nome Tailterm teste e o identificador fornecido na linha de comando.
Preserve esse identificador nas renovações.

## Tailterm Prova

O esquema `TailtermProva` instala no simulador o app otimizado com as condições
de compilação de Release. O nome visível é Tailterm Prova e o identificador
termina em `.prova`, com contêiner próprio. Os alvos de interface
`TailtermProvaUITests` e `TailtermUITests` executam na configuração Prova.
Os exemplos de Debug ficam fora da seleção padrão do esquema Prova.
Os testes de função em `ios/UITests` podem ser selecionados com
`-only-testing:TailtermUITests/Classe/testAlgo_P030`.
O esquema `Tailterm` arquiva Release. A consulta e o login
continuam desligados.

Nos simuladores, `DurableFile.protect` e `DeviceStorage.probe` dispensam apenas
a confirmação da classe de proteção informada pelo sistema de arquivos.
O pedido de proteção e a conferência da exclusão de backup continuam em
`DurableFile.protect`. No aparelho, os dois pontos exigem a classe completa em
Debug, Release e Prova. Os ganchos de teste continuam restritos a Debug.

`testManualMachineSurvivesRelaunch` parte de um simulador descartável,
adiciona uma Máquina pela tela sem argumentos de exemplo e confere a lista
depois de encerrar e reabrir o processo, no iPhone e no iPad simulados.
O CI seleciona somente esse teste no passo da Prova. O job do iPhone
compara os ajustes efetivos da Release e da Prova no simulador com
[`prova-settings.tsv`](../../ios/Scripts/prova-settings.tsv), confere os
esquemas e verifica as condições de compilação e a otimização do app e dos
pacotes também no SDK de aparelho. Na comparação, os componentes de caminho
derivados dos nomes Release e Prova são normalizados. A compilação das duas
verificações de proteção usa as condições do módulo que contém cada função.
O CI confere os destinos dos frameworks, exige o serviço de Chaves de
aparelho nos dois apps e varre os bundles Release e Prova pela mesma lista
de dublês, com controle positivo em Debug. Uma falha da Prova aparece no
resumo e reprova o job depois da execução de Debug. A parte 1 de cada
aparelho executa a Prova mesmo quando Release e toda a suíte Debug são
reaproveitadas. O planejamento reserva tempo da parte 1 para a Prova, e
`macos` exige a aprovação Prova da parte 1 do iPhone e do iPad. A prova de tela cobre a gravação local observável após reabrir o app.
Ela não comprova proteção efetiva de arquivos, Chaves no aparelho, assinatura
de distribuição nem Tailscale real.

## Transporte e servidor de teste

`ios/Scripts/transport.sh PASTA product|simulator|test` compila `ios/Transport` com o gomobile. O Go vem de go.dev com
SHA-256 fixo. O gomobile, o gobind e as dependências vêm de `go.mod` e `go.sum`. O módulo que o gomobile
gera não tem `go.sum`, e o Go o confere em sum.golang.org. Ferramentas e caches ficam em PASTA. Nada usa sudo
nem o Go da conta. O framework vai para `ios/Packages/TransportBridge/build`, fora do Git.

| | `product` | `simulator` | `test` |
| --- | --- | --- | --- |
| Alvo | iPhone e iPad, arm64 | Simulador | Simulador |
| Marca do Go | nenhuma | nenhuma | `tailtermtest` |
| Usado por | Release e `install.sh` | Prova | Debug no simulador |

O desvio para o servidor de teste precisa das duas marcas: `tailtermtest` no Go e `TAILTERMTEST` no Swift, esta só em
Debug para o simulador. `test-code.sh` procura os nomes dele em todos os arquivos do app: em Release e Prova
nenhum pode existir, e no build de teste todos têm de existir. Assim, um nome que mudou não passa despercebido.

`check.sh` inicia [o servidor de teste](../../ios/Transport/README.md#servidor-de-teste-do-app) para cada família e o liga à
própria vida por um descritor aberto. Se `check.sh` termina, mesmo morto, o servidor também termina. `test-ci.sh` prova
isso no Linux, em todos os cenários.

Se os testes, a exportação ou o mínimo de imagens falham no iPhone, `check.sh` guarda a falha, limpa o simulador e segue
para o iPad. No fim, imprime as folhas de contato que existem, diz qual aparelho falhou e sai com o primeiro código de
erro. Um sinal, como o do cancelamento, encerra na hora. Para o log de uma falha, `extract-sheets.py PASTA partial`.

## Conexão

Fatia Ponte, de alto risco. Todos os IDs continuam com aceite pendente. A Sessão vai
ocupar esta página: por enquanto, a conexão aberta só oferece Desconectar.

**Release não entra em nenhuma Máquina.** O app já guarda identidades em
`DeviceStorage`, mas `MachineServices.access` continua nulo até a consulta real. A página
diz que esta versão ainda não consegue conferir a identidade das máquinas.
No simulador, `TestComposition` monta o `SSHAccess` de produção
sobre `TestTrustStorage`, em memória, um resolvedor e uma rede fictícios e o servidor de
teste. Esses nomes só existem com `TAILTERMTEST`, e `test-code.sh` os procura nos dois builds.

- `ConnectionWindow` guarda uma tentativa por janela. Trocar de Máquina, Voltar e
  Desconectar encerram a anterior. Girar e redimensionar não encerram.
- Só Confiar e conectar confia, e só depois de a folha ficar parada por 0,5 s. Enter,
  arrastar e tocar fora não respondem. Esc e Recusar são as únicas recusas.
- Sair da página, tentar de novo ou fechar a janela cancela a tentativa e não responde nada: a
  recusa valeria para todas as janelas que esperam a mesma chave. Access passa a pergunta
  para a próxima. A pergunta pendente não mantém `ConnectionWindow` viva, e
  `ConnectionScenes` encerra a tentativa quando o sistema desliga a janela.
- A janela que espera a resposta de outra mostra "Responda na outra janela", com Mostrar e
  Cancelar. Mostrar segue `elsewhere`, a janela que pergunta agora. Nunca responde nem cria
  janela: se a outra fechou, nada abre, e se o sistema recusar, a página diz.
- Tentar de novo não conecta a uma Máquina que saiu da lista.
- Fechar a página de Aprovação não cancela o login. O painel permite reabri-la. O aviso
  atrasado de uma página não fecha a seguinte. Só a
  URL aceita por Access abre, e nunca vai a log.
- Na identidade trocada não há como prosseguir.
- As duas folhas de identidade têm o nome curto no título e o DNS completo logo abaixo, ou "Conecta por" e o que foi
  digitado (HM6).
- Se a conexão cai com a pergunta da identidade aberta e sem toque, nesta janela ou na outra
  por quem ela espera, a página diz que a identidade não foi salva, e só quando o registro lido naquele instante confirma
  isso. Depois de um toque, com a identidade já salva por outra janela
  ou pela lista, ou com o registro ilegível, vale o texto comum de queda. A decisão fica em `ConnectionEnding` e
  `ConnectionWindow`. O texto da primeira máquina de consulta já existe em `ConnectionEnding` (`.firstSeed`), ainda sem
  quem o use: a lista não faz login no app, e `listQuery` ainda precisa levar a ela o motivo.

| ID | Design | Teste no iPhone e no iPad | Limite a conferir |
| --- | --- | --- | --- |
| P-042 | 6 | `testEachRefusalSaysWhy` (fora do ar), `testEndingsSayWhatHappenedAndWhatToDo`, `testEveryPageDrawsInBothThemes` | VPN desligada e endereço fora da tailnet têm só texto e desenho aqui. A decisão é de [Access](../Access/README.md), e a rede real fica para o aparelho |
| P-045 | 1.3 | `testTrustLoginAndDisconnect`, `testOnlyTheTrustButtonTrusts`, `testFingerprintKeepsEveryCharacterInGroups`, `ConnectionWindowTests` (várias janelas), `QuestionDropTests`, `ConnectionScenesTests`. Só no iPad: `testTheQuestionIsShownAndPassesOn`, com duas janelas reais | Gravação durável e VoiceOver no aparelho. Esc e Enter num teclado físico: o XCTest só entrega ⌘. ao app, que recusa como o Esc |
| P-046 | 1.3, 11.3 | `testChangedIdentityHasNoWayPast` | Falta mostrar a identidade esperada. A orientação de remover e adicionar de novo depende de Remover e tem de existir antes de o login ser ligado em Release. A das máquinas de consulta depende da consulta real |
| P-047 | 6 | `testEachRefusalSaysWhy` (login e política) | Usuário inexistente tem só texto e desenho |
| P-048 | 1.4, 11.6 | `testApprovalIsGrantedOrCancelled` | A página do Tailscale e os outros apps, no aparelho. O teste usa uma página local |
| P-049 | 1.4, 11.6 | `testApprovalIsGrantedOrCancelled` (recusada) | Troca de link e prazos ficam provados em Access. Expirada e queda têm só texto e desenho |
| P-050 | 1.4, 11.6 | `testApprovalIsGrantedOrCancelled` (Cancelar) | Reconexão de uma Sessão e Arquivos |

A ponte com o framework é provada em `BridgeTests`, também nos dois aparelhos: bytes nos
dois sentidos, fim retido, canais recusados, aviso antes da recusa, espera por
Aprovação e 100 ciclos de abrir e cancelar.

## Build boundary

Run `ios/Scripts/check.sh` from the checkout on a Mac with Xcode 26+, Python 3
and an installed iOS 26+ simulator runtime. Both scripts check the SHA-256 of
[the XcodeGen 2.49.1 archive](https://github.com/yonaskolb/XcodeGen/releases/tag/2.49.1)
before extraction. Project, plist and DerivedData are temporary. Seven local
products link into the same iOS app, including Directory from TailtermKit.
Keep both the local package list and the app dependencies in `ios/project.yml`
in sync when adding packages. No signing team, extension or entitlement is
required for the check. Only `install.sh` requests provisioning. See the
[installation steps](../../README.md#iphone-e-ipad).

The icon uses the central 72 units of Android's 108-unit launcher layers,
with the Cauda paths, 8-unit round strokes and gradient from
`app/src/main/res/drawable/ic_launcher_{foreground,background}.xml` and
`values/art_colors.xml`. Mark and Surface carry the light and dark launch
variants. The app reads the same JetBrains Mono font and OFL as Android.

## What can be checked on Linux

- `ios/Scripts/test-ci.sh` checks the Kotlin index extractor and simulator
  selection with synthetic inputs. `actionlint .github/workflows/ios.yml`
  checks workflow syntax. A documentation-only main push must run Swift
  even if it cancels the preceding run. A documentation-only PR may skip it.
- Generate with XcodeGen 2.49.1 in a disposable copy using
  `xcodegen generate --no-env --spec ios/project.yml`. Check the generated
  plist, application target, seven linked products and two test bundles in
  the shared scheme. This step does not use Apple's SDK.
- The offline Linux job compares each evaluated SwiftPM iOS platform with
  the deployment target in `ios/project.yml`. To reproduce, pipe
  `swift package --package-path PATH dump-package` to
  `swift ios/Scripts/check-platform.swift` from the checkout root.
- Run `swift test -j 2 --package-path PATH -Xswiftc -warnings-as-errors` for
  each package under `ios/Packages`. The CI does it with `ios/Scripts/test-packages.sh`,
  which gives each package a limit and names the tests still open when it ends.
  A package must also pass on one core: `taskset -c 0 swift test …`. See [WorkspaceLayout](../WorkspaceLayout/README.md)
  for column and Back rules.

## Xcode checks

GitHub-hosted macOS 26 runs Xcode 26.5 in parallel for iPhone and iPad.

Each device has one to three jobs, such as `simulator (iPhone, 1)` and `simulator (iPhone, 2)`.
Linux decides before asking for a Mac: it reads the stored results, and divides the
classes by the time each one took (`TIMES` in `ios/Scripts/mac_results.py`). A class
without a time joins the lighter job. As few jobs are asked for as keep each one,
build included, within 45 minutes. A class that alone passes that is a warning.
Every class belongs to exactly one job, and the first one also proves Release and the
Debug build. A Mac runs the missing classes of its own share and stores its own
results. A class that Linux did not expect to run, after a change of Xcode or of
simulator, still runs in its job, which may then take longer than expected. The
required check `macos` asks each planned job for its proof and fails when a job is
cancelled or absent, proves another commit or another list of classes, or when a
class of either device lacks its result or media.

The check builds Release for generic iOS with signing disabled. It creates
one disposable simulator of each family and runs the hosted unit tests and
UI tests in Debug. The unit tests measure the bundled font at 12 pt. For
each family, inspect Machines, Session and Files in portrait and landscape,
light and dark. On iPad the UI test also lays out 320, 375, 500, 744, 834,
1133, 1194 and 1366 pt in each appearance. These are fixed-width views
scaled down after layout if needed, not changes to the system window.
The tests sample the system bar in window screenshots, check that the fixed
sidebar has no toggle, and exercise opening and closing the overlay in portrait
and at 834 and 1194 pt. The same Machine, Session and Files must remain selected.
The log and exported attachments stay in the local results directory or
the seven-day CI artifact. Check for clipping, correct Back destinations
and the three simultaneous areas at 1366 pt.

Before creating each simulator, the check reserves an unused name in its
private work directory. It records the UUID there directly from simctl.
The EXIT trap and an independent `always()` step use the same cleanup.
Only a unique match for the reserved name and, when available, the recorded
UUID can be deleted. Pre-existing Tailterm names are listed for diagnosis
because an owner may be running a local check. The build step has a 70-minute
limit inside the 90-minute job to leave time for cleanup. On Linux,
`timeout 240 ios/Scripts/test-ci.sh` exercises both success and failure,
including SIGKILL during creation and testing, with simulated Apple tools.
`test_sheets.py` runs `contact-sheets.swift` there without AppKit and compares
the names it prints with the allowlist in `extract-sheets.py`.

Actual window resizing, accessibility, launch appearance, signing and
renewal on both physical devices remain manual acceptance work.

## Retrieving synthetic screenshots when artifact storage is full

The artifact upload is best effort. A failure emits a warning and a job summary.
The build, both test suites and synthetic media generation remain required. After a successful
test run, the Mac uses AppKit to compose only the explicitly named Debug
attachments from the app window. During the light portrait sidebar test, the
iPad test runner marks the beginning and end of the interaction in its own
temporary directory. The Mac records this interval on the disposable simulator,
then compresses it with `avconvert`. No physical device or desktop is recorded.

The log holds 14 JPEG sheets (180 KiB each at most), individual PNGs
(320 KiB each at most) and ten MP4 recordings (3.9 MB each at most) in
collapsed groups. The recordings cover the sidebar, adding a Machine,
saving Seeds, moving a key, connecting on each device, two windows at the same question,
leaving the manual list, removing a Machine, and a removal in the window beside an edit. The allowlist in `extract-sheets.py`
enumerates the expected names.
Each file uses 4096-character base64 chunks and its own SHA-256 digest. To extract them, use the numeric job IDs of every simulator job and a new directory.

```sh
for id in JOB_IDS; do gh run view --job "$id" --log; done | ios/Scripts/extract-sheets.py NEW_DIRECTORY
```

The extractor rejects missing, duplicate, oversized or corrupted sheets, and
never takes output paths from arbitrary attachment names.
