# Universal app shell

## Telas de Máquinas

Fatia Base de alto risco. Todos os IDs continuam com aceite pendente.
O app oferece cadastro, opções e ajustes locais. Em `MachineServices.reach`, `enabled` liga a consulta automática e o login em Debug.
Release mantém `false`. Para desligar, mude o valor de Debug para `false` e gere outro build
com o mesmo identificador. Confiança, Seeds, Opções, Recentes e cache permanecem no aparelho.
Sem consulta, salvar Seeds e desbloquear o aparelho só atualizam dados locais.
A lista e as conexões usam o mesmo `SSHAccess` e `TrustStore`, com `SystemResolver`,
`TransportDialer` e redes desconhecidas. Cada janela reserva a apresentação no `ListAsker`.
Uma busca automática espera uma janela ativa com a lista visível. Puxar a lista,
usar ⌘R ou tocar em Tentar de novo inicia a tentativa nessa janela, seguindo a ordem
das Seeds. Ajustes, Opções, Sessão e Arquivos liberam a fila ao fechar a folha.
A lista permite responder na outra janela ou reabrir a página de Aprovação.
O simulador de testes exige `-product-network` para usar a rede de produto. Os exemplos
não a usam. `-login-off` exercita o caminho desligado em Debug.

Tocar na linha abre a página da conexão, descrita em [Conexão](#conexão). O botão ⋯
e o menu de contexto oferecem Opções e, com Acesso, [Arquivos](Files.md).
Não há Tela remota. Tirar da lista manual e
Remover ficam em Opções, conforme
[Machines](../Machines/README.md#homônimas-retirar-e-remover-na-tela).
O cache serve à apresentação da lista. Não autoriza conexão. Abrir Opções nunca muda Recentes.
A abertura do terminal ou do canal de Arquivos chama `MachineList.opened`, que confere a marca antes de gravar em Recentes.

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
de compilação de Release acrescidas de `PROVA` para habilitar o login. O nome visível é Tailterm Prova e o identificador
termina em `.prova`, com contêiner próprio. Os alvos de interface
`TailtermProvaUITests` e `TailtermUITests` executam na configuração Prova.
Os exemplos de Debug ficam fora da seleção padrão do esquema Prova.
Os testes de função em `ios/UITests` podem ser selecionados com
`-only-testing:TailtermUITests/Classe/testAlgo_P030`.
O esquema `Tailterm` arquiva Release. A consulta e o login
continuam desligados em Release.

Na parte 1 de cada simulador, o CI exige um Mac descartável hospedado pelo GitHub
e reserva até 19 minutos para verificar a rede antes do build. São até 180 segundos
para resolver o nome e conectar no simulador. A reserva inclui a criação,
a inicialização e a limpeza do simulador. A divisão inclui a Prova e quatro
minutos de rede no alvo de 45 minutos da parte 1. Se a rede consumir os
19 minutos inteiros, a parte que cabe no alvo chega a no máximo 60 minutos
dos 70 disponíveis. O simulador resolve
a primeira Seed padrão pelo `/etc/hosts` com `getaddrinfo` e abre uma conexão TCP
em 100.64.0.1:22. Se a verificação falhar, o build para.

Durante a Prova, um auxiliar reserva a porta e entrega o descritor ao processo
comum, que encaminha os bytes ao servidor de teste do próprio runner. O servidor
roda sem privilégios. O app usa o transporte, o resolvedor e a confiança de produto.
A saída restaura os nomes e remove o apelido local. `testSearchAndTerminal_P013`
confirma a chave, verifica a resposta, abre acorn e lê a saída do comando no terminal.
C1, C28, C29 e C36 seguem abertos. Este ensaio não prova Chaves, bloqueio,
assinatura nem Tailscale reais.

Nos simuladores, `DurableFile.protect` e `DeviceStorage.probe` dispensam apenas
a confirmação da classe de proteção informada pelo sistema de arquivos.
O pedido de proteção e a conferência da exclusão de backup continuam em
`DurableFile.protect`. No aparelho, os dois pontos exigem a classe completa em
Debug, Release e Prova. Os ganchos de teste continuam restritos a Debug.

`testManualMachineSurvivesRelaunch` parte de um simulador descartável,
adiciona uma Máquina pela tela sem argumentos de exemplo e confere a lista
depois de encerrar e reabrir o processo, no iPhone e no iPad simulados.
O CI executa cada teste da Prova em um simulador limpo. O job do iPhone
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
`macos` exige a aprovação Prova da parte 1 do iPhone e do iPad. A prova de tela cobre a gravação local após reabrir o app, a consulta e a saída do terminal.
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

Fatia Ponte, de alto risco. Todos os IDs continuam com aceite pendente. Quando
a conexão abre, a [Sessão](#sessão) ocupa esta página.

**Release não entra em nenhuma Máquina.** O app já guarda identidades em
`DeviceStorage`, mas `MachineServices.access` é nulo nessa configuração. A página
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
  janela: se a outra fechou, nada abre, e se o sistema recusar, a página diz. A cada toque que
  falha, o aviso sai, volta e é anunciado.
- Tentar de novo segue a regra de [reabertura](#reabrir-a-mesma-máquina).
- Fechar a página de Aprovação não cancela o login. O painel permite reabri-la. O aviso
  atrasado de uma página não fecha a seguinte. Só a
  URL aceita por Access abre, e nunca vai a log.
- Na identidade trocada não há como prosseguir: a folha nunca oferece continuar, substituir nem
  redefinir. Uma linha sem marca de identidade pede que a pessoa atualize a lista.
- A folha "A identidade de {máquina} mudou" diz se a conexão foi recusada antes de entrar ou encerrada.
  Mostra "Salva neste aparelho", com a chave da confiança gravada para o cadastro da Máquina tocada,
  e "Recebida agora", cada uma com o tipo da chave e, em ECDSA, a curva. Sem chave salva legível,
  ou quando a Máquina foi removida ou adicionada de novo depois do toque, mostra só a recebida. Isso vale
  também com a folha já aberta.
- Com duas impressões na folha, o VoiceOver diz qual cada botão copia: "Copiar a impressão salva neste
  aparelho" e "Copiar a impressão recebida agora". Na tela e no Controle por Voz, os dois são "Copiar".
- A folha aparece com o aviso. Quando a leitura termina em até 1 s, a salva aparece antes da recebida.
  Se a leitura demora mais, a recebida aparece em 1 s e o que a leitura trouxer depois vai abaixo.
  Assim, a chegada da chave salva mantém a posição do que já está na tela.
- Só a Máquina adicionada à mão que a consulta não informa com identidade, e que Remover aceita, tem
  orientação: "Se você a reinstalou, remova-a e adicione de novo." Ela só vale para o cadastro tocado, e
  sai se a Máquina for removida ou adicionada de novo. Nos outros casos a folha mostra as
  impressões e nenhuma orientação, porque nenhuma tela ainda confere a identidade nova.
- "A conexão foi encerrada." só aparece depois de uma conexão aberta. Antes disso, a página de uma Máquina
  removida ou com a identidade trocada diz "O Tailterm não se conectou."
- As duas folhas de identidade têm o nome curto no título e o DNS completo logo abaixo, ou "Conecta por" e o que foi
  digitado (HM6).
- Se a conexão cai com a pergunta da identidade aberta e sem toque, nesta janela ou na outra
  por quem ela espera, a página diz que a identidade não foi salva, e só quando o registro lido naquele instante confirma
  isso. A janela que esperava a resposta de outra termina com "Conecte de novo e responda logo, aqui ou
  na outra janela.", a menos que ela já tenha respondido a essa pergunta, mesmo que depois comece outra
  tentativa. Depois de um toque, com a identidade já salva por outra janela
  ou pela lista, ou com o registro ilegível, vale o texto comum de queda. A decisão fica em `ConnectionEnding` e
  `ConnectionWindow`. A consulta registra o motivo da interrupção em `SearchStop`.

| ID | Design | Teste no iPhone e no iPad | Limite a conferir |
| --- | --- | --- | --- |
| P-042 | 6 | `testEachRefusalSaysWhy` (fora do ar), `testEndingsSayWhatHappenedAndWhatToDo`, `testEveryPageDrawsInBothThemes` | VPN desligada e endereço fora da tailnet têm só texto e desenho aqui. A decisão é de [Access](../Access/README.md), e a rede real fica para o aparelho |
| P-045 | 1.3 | `testTrustLoginAndDisconnect`, `testOnlyTheTrustButtonTrusts`, `testFingerprintKeepsEveryCharacterInGroups`, `ConnectionWindowTests` (várias janelas), `QuestionDropTests`, `ConnectionScenesTests`. Só no iPad: `testTrustInAThirdOfTheWindow`, num terço da janela, e `testTheQuestionIsShownAndPassesOn`, com duas janelas reais | Gravação durável e VoiceOver no aparelho. Esc e Enter num teclado físico: o XCTest só entrega ⌘. ao app, que recusa como o Esc |
| P-046 | 1.3, 11.3 | `testChangedIdentityHasNoWayPast`, `IdentityMismatchTests`, `theKeysOfARowNeverComeFromTheNextRegistration` | Falta a tela de conferir a identidade nova, e com ela a orientação dos outros casos. A volta depois de bloquear é provada saindo do app. O bloqueio real, no aparelho |
| P-047 | 6 | `testEachRefusalSaysWhy` (login e política) | Usuário inexistente tem só texto e desenho |
| P-048 | 1.4, 11.6 | `testApprovalIsGrantedOrCancelled` | A página do Tailscale e os outros apps, no aparelho. O teste usa uma página local |
| P-049 | 1.4, 11.6 | `testApprovalIsGrantedOrCancelled` (recusada) | Troca de link e prazos ficam provados em Access. Expirada e queda têm só texto e desenho |
| P-050 | 1.4, 11.6 | `testApprovalIsGrantedOrCancelled` (Cancelar) | Reconexão de uma Sessão e Arquivos |

A ponte com o framework é provada em `BridgeTests`, também nos dois aparelhos: bytes nos
dois sentidos, fim retido, canais recusados, aviso antes da recusa, espera por
Aprovação e 100 ciclos de abrir e cancelar.

## Reabrir a mesma Máquina

Reconectar em Arquivos e na Sessão e Tentar de novo na conexão perguntam a uma só regra,
`MachineList.reopening`, em `Reopening.swift`. A janela guarda a Máquina da
última abertura. A lista pode atualizar os endereços sem mudar a identidade.

| O que a lista tem agora | Resposta |
| --- | --- |
| A mesma identidade (`MachineID`), sem conflito de endereço manual | Abre como está na lista, com o usuário das Opções atuais e a marca do cadastro atual. Sem marca na linha, o login é recusado. |
| Uma parecida com outro nome completo, ou qualquer nome completo no endereço manual, mesmo com a linha manual presente, lista incompleta ou só cache | Pede para escolher. |
| A mesma, mas repetida na consulta e por isso sem identidade | Pede para escolher. |
| Só uma linha adicionada, sem nome completo, com toda a lista legível | Pede para escolher. |
| Nada dela, e alguma fonte não respondeu, está bloqueada ou danificada | Abre com o último estado conhecido. O Acesso ainda confere a confiança. |
| Nada dela, com toda a lista legível | Removida. É a única resposta definitiva. |

A lista é legível quando a última consulta respondeu e as Máquinas adicionadas,
o cadastro e a confiança puderam ser lidos. Uma Máquina adicionada pelo nome
curto e depois descoberta também pede escolha, porque a tailnet dela nunca foi
vista. Com Opções ilegíveis, só uma marca presente e igual conserva as últimas
Opções. Sem ela, o usuário volta ao padrão e a Máquina indica que desconhece as Opções.
Sessão e Arquivos conservam a última edição legível das Opções da mesma marca, inclusive
quando a lista se atualiza com o enlace aberto.

Pedir escolha não inicia conexão. Tocar na linha de uma Sessão volta sempre a ela,
mesmo encerrada, com a última saída à vista. O VoiceOver anuncia “Voltar a”. Sem
Sessão, a linha do endereço inicia um login e anuncia “Conectar a”. Em Arquivos,
o toque mantém uma visita ativa e abre outra se a visita pelo endereço já terminou.
Nenhuma linha guarda um pedido. Sair pela barra, pelo gesto ou por Ver máquinas
não muda o efeito do próximo toque.

Reconectar, Tentar de novo, reabrir após o bloqueio e qualquer reabertura sem
escolha explícita seguem a tabela. Atualizar a lista nunca transfere uma conexão
para outra identidade. “Pede para escolher” tem causa própria, `AccessError.chooseMachine`,
que só o app produz. Para nomes, a página e a faixa dizem “Escolha a máquina na lista”
e “O Tailterm não conseguiu confirmar qual delas é {máquina} e não se conectou.”,
com o nome completo na tailnet ou, sem ele, o nome curto.

Quando um nome completo aparece no endereço, a página de falha dá lugar ao aviso,
sem Tentar de novo. Na Sessão encerrada ele fica sob a saída. Em Arquivos, na faixa
sobre a pasta. Cada painel do iPad atua só na própria conexão.

- Com a linha do endereço, o título é “Escolha como conectar”. O texto é “Um nome da
  lista tem agora o endereço {endereço}. Pode ser outra máquina, e o Tailterm não se
  conectou.” Só a Sessão encerrada acrescenta “Conectar abre um terminal novo e apaga
  a saída desta tela.” A ação principal é “Conectar a {endereço}”, seguida de
  “Ver máquinas” com contorno. Em Arquivos o VoiceOver acrescenta “em Arquivos”
  ao nome da primeira ação. Nem ⌘R nem Return acionam Conectar.
- Sem a linha do endereço, mas com o nome, o título é “Escolha a máquina na lista”.
  O texto é “O endereço {endereço} não aparece mais na lista. Para conectar, escolha
  pelo nome.” Só há Ver máquinas, como ação principal. Sem os dois, vale o aviso de
  máquina ausente.

Conectar confere a linha de novo. Se ela saiu, o aviso muda e é anunciado sem
conectar. A tentativa usa a identidade, o usuário e a marca atuais da linha do
endereço. O Acesso pergunta pela primeira chave e recusa uma diferente da salva.
Falhar ou cancelar devolve o mesmo aviso, quantas vezes for preciso. A última
saída só sai quando o terminal novo abre. Só uma Sessão fica viva para a linha.

Com letra maior, os botões ficam empilhados à vista e o texto rola. Nos tamanhos
de acessibilidade a página não desenha o símbolo nem guarda o lugar dele; o
progresso de Conectando a… fica
(`testTheSymbolGivesItsPlaceToTheTextAtAccessibilitySizes`). O endereço
pode mudar de linha nos separadores. Na página, o foco vai ao título com o texto.
Na Sessão e em Arquivos, o aviso é anunciado uma vez, sem mover o foco.
Ver máquinas leva à lista e abre a lateral recolhida do iPad. Se Arquivos veio
de uma Sessão, ela continua aberta ao lado da lista no iPad e fora da vista
na pilha, onde a lista é outra página. Ver máquinas não fecha a Sessão.
Fechar aba retira o terminal e seu aviso da tela. Se Arquivos estiver ao lado,
a visita continua aberta e Voltar leva à lista sem passar pela aba fechada.

Na página do terminal, a janela continua escura enquanto exibe a última saída
durante o login. Se outra janela trouxer essa saída para si, a página de login
continua oferecendo Cancelar na janela que iniciou a tentativa.

Se o aviso de proteção ocupa o lugar da lista, Ver máquinas leva a ele.
A lista acompanha Arquivos enquanto a visita está visível. Com os dois painéis
lado a lado, só o aviso de escolha de Arquivos tira a indicação de linha atual.
Sem Arquivos à vista, o aviso de escolha da conexão ou da Sessão tira essa indicação.
Ver máquinas fecha a busca, que poderia esconder uma homônima, e pede o foco
do VoiceOver para o título da lista ou do aviso de proteção. Só a pessoa sabe
qual linha escolher. O VoiceOver lê título e texto de uma vez. `trust(.refreshRequired)` continua com o
texto e as ações dele.

Sem consulta real não há prova de remoção. Quem fizer Remover precisa encerrar
as janelas daquela Máquina na hora, em vez de esperar esta regra. O login disca o
nome completo, e as telas mostram o curto. Quando há homônimas, o completo aparece na lista,
em Opções e nas folhas de identidade, e não no título de Arquivos nem da conexão.

A resposta leva a marca do cadastro (`IdentityMark`). Se a Máquina mudou de dono ou a
confiança foi redefinida e ela já não está na lista, a marca antiga não vale e o login
recusa, sem herdar Opções. Atualize a lista e abra pela linha.

O aviso de proteção e uma visita aberta não se atrapalham: a pasta fica, a confiança
danificada recusa a reconexão, e depois de redefini-la o login pergunta a identidade.
Ver `theProtectionNoticeAndAnOpenFolderLeaveEachOtherAlone` e, com os dois na tela do iPad,
`testProtectionNoticeBesideAnOpenFolder`.

`AppTests/ReopeningTests.swift` percorre 81 estados das quatro fontes com cinco
tipos de linha, em Arquivos e na conexão. `ReopeningTests` de Machines cobre
nomes, endereços, consultas sem resposta e Opções. `testNoRowIsTheCurrentOneWhileInDoubt`, em
Arquivos e na conexão, monta no iPad a lista com as duas homônimas ao lado do aviso.

## Sessão

A página da Máquina mostra o terminal enquanto há Sessão, no lugar da página de conexão. O código está em
[ios/App/Session](../../ios/App/Session).

| Peça | Dono | Papel |
| --- | --- | --- |
| `Sessions` | app | Uma Sessão por Máquina, até a fatia Abas. Avisa todas quando o app vai ao fundo e volta |
| `LiveSession` | `Sessions` | Conexão, leitor único, emulador, Lease, cópia e motivo do fim. Nenhuma vista a possui |
| `AccessPTY` | `LiveSession` | Liga o `PTYChannel` de Access ao `PTY` de Shell e guarda a causa que Access deu, com a chave apresentada |
| `ConnectionWindow` | janela | Tentativa de conexão, folhas e qual Sessão a janela mostra. Sair da página cancela a tentativa, mas não encerra a Sessão |
| `TerminalCanvas` | vista | Desenha, recebe teclas e gestos. Pode sumir e voltar sem perder nada |

Regras:

- A Sessão guarda a identidade da Máquina com que abriu. Máquinas, Arquivos e Sessão usam o mesmo `MachineID`.
  `ConnectionIdentity` reconhece só a identidade de abertura. Uma Sessão por endereço nunca
  pertence ao nome completo que aparecer ali, mesmo que seja o único. Tocar nesse nome em outra
  janela não transfere a escrita (`testAnAddressNeverAdoptsAFullName`). Uma Sessão por nome
  completo acompanha a mudança de endereço. O usuário e as opções vêm da própria linha
  (`testEachRowHasItsOwnSession`, `testReconnectingFollowsTheIdentity`).
- "Sessões fora da lista", no alto da lista, tem as Sessões a que nenhuma linha leva, abertas ou encerradas: a Máquina saiu
  da lista, o nome curto passou a ter homônimas, ou a linha já leva a outra Sessão da mesma Máquina. O toque só volta à
  Sessão, nunca conecta. Fechar a aba tira a linha. Quando o aviso de proteção ocupa o lugar da lista, ficam só as Máquinas
  adicionadas à mão, e a seção tem as Sessões de todas as outras (`testSessionsOutsideTheListAreInSight`). A busca filtra a
  seção, e antes de a lista chegar ela não existe
  (`testAShortNameNeverBecomesOneOfTwoMachines`, `testARowWithAProblemHidesNoSession`, `testASessionOutsideTheListStaysWithinReachUntilItCloses`,
  `testTwoSessionsOfOneRowAreBothWithinReach`, `testNothingIsOutsideAListThatHasNotCome`).
- Sessão e Arquivos usam enlaces distintos. No iPad, alternar entre Arquivos e a Sessão da mesma Máquina mantém a pasta aberta.
  No iPhone, voltar de Arquivos à lista encerra a visita.
  Remover encerra os enlaces daquela identidade. Só conta e encerra uma Sessão por endereço ao remover o próprio endereço.
- Reconectar só tira a Sessão encerrada quando outra a substitui. Se a Máquina saiu da lista ou há homônimas, a última saída
  continua à vista, com o motivo e Ver máquinas (`testReconnectingToARemovedMachineOpensNothing`).
- O que a pessoa digita chega na ordem, uma vez, só à Máquina e pela janela em que ela digitou, e só depois de a conexão
  responder. `InputPromiseTests` gera sequências de digitar, Enter, ditar, colar pouco e muito, soltar texto que chega ou
  falha, perder o foco, sair, voltar, resposta atrasada, trocar entre três janelas, falta de espaço, queda e reconexão, com
  homônimas. Um modelo decide só pelos gestos o que chega, o que é descartado e que aviso aparece.
- Uma regra vale para tudo o que reserva lugar na fila: colagem, texto solto, ditado, texto de várias linhas e a resposta à
  pergunta da colagem. Se o texto não entra, nada do que foi digitado depois dele sai, porque um Enter executaria outra linha.
  Isso inclui o texto provisório e Ctrl ou Alt. A regra está em `TerminalInput.giveUp`, e a pessoa é sempre avisada
  (`aPlaceThatStaysEmptyTakesWhatCameAfterIt`, `aPlaceThatStaysEmptyTakesTheCompositionToo`).
  **Limite decidido:** ela alcança o que foi digitado até o aviso. O descarte e o aviso acontecem no mesmo passo, e o aviso fica
  5 s e é falado pelo VoiceOver. O que se digita depois dele é entrada nova e sai: quem continua a mesma linha sem olhar envia
  só o resto dela. Está na tabela, em "Texto arrastado pendente".
- Durante a verificação e enquanto a Sessão não chega a esta janela, nada é guardado para depois. A faixa diz por quê na hora, e
  um aviso repete a perda assim que dá para escrever, mesmo que a faixa tenha durado um instante.
- Uma perda só é avisada com a página à vista. Com a janela fora de vista, ou sob o alerta de uma colagem ou uma folha do
  app, ela espera, e a que ainda estava na tela é avisada de novo na volta (`testALossIsToldInSight`,
  `testALossWaitsBehindAQuestionAndASheet`). Vale também para a Sessão que chega com a folha já aberta
  (`testASessionThatComesUnderASheetIsCovered`). Entre duas perguntas, sem alerta na tela, o aviso sai na hora
  (`testALossBetweenTwoQuestionsIsToldAtOnce`). Se outra perda vem antes de o aviso sair da tela, ele diz a primeira e que o
  digitado depois também se foi (`testALaterLossIsToldWithTheFirst`, `testASecondLossSaysAllOfIt`). O aviso de uma cópia aparece junto com o da perda
  (`testACopyDoesNotHideALoss`).
- Ctrl e Alt da faixa valem para a próxima tecla: tocados durante uma composição, o texto provisório sai antes, sem eles
  (`ctrlIsNotForTheTextBeforeIt`). A tecla que só move a seleção ou apaga a composição também os gasta
  (`aKeyThatStaysHereTakesCtrl`, `aCompositionErasedByTheKeyboardTakesCtrl`).
- Com uma seleção, as setas, Esc e os dois Enter agem nela e não soltam a composição
  (`testAKeyOfTheSelectionSendsNoComposition`, `theEnterOfTheKeypadFinishesASelection`). Durante a verificação elas também agem na
  seleção, e isso não é perda (`testAKeyOfTheSelectionDuringACheckIsNoLoss`).
- Tecla segurada para de repetir quando muda aquilo para que foi apertada: a seleção começa ou acaba, ou algo se perde. Assim
  não passa da seleção à Máquina, nem executa a linha que perdeu o texto (`testAHeldKeyStopsWithWhatItWasFor`). Também
  para quando começa um texto provisório, que um Esc repetido apagaria.
- O giro da roda é só para o programa que estava na tela. O que ele não chegou a receber some com ele, na fila do app e na do
  Shell, também se outro programa vem em seguida ou se o mesmo muda o modo do mouse (`theWheelOfAProgramThatEndedGoesNowhere`,
  `theWheelInTheShellGoesWithItsProgram`, `theWheelIsNotForTheNextProgram`).
- O ditado substitui só o texto provisório dele. O que o teclado compunha antes sai primeiro, quando o sistema diz que o
  modo é ditado (`testDictationKeepsWhatWasComposedBeforeIt`). Entre o fim da gravação e o resultado, o que se
  digita é digitado: um Enter ali é Enter, e o que o teclado compõe também sai antes do resultado
  (`testKeysBetweenARecordingAndItsResultAreKeys`), também com o modo ainda em ditado. Se um Enter já mandou o que o ditado
  mostrava, o resultado igual não entra de novo na linha seguinte (`testKeysAfterARecordingAreKeysInEveryMode`).
- Um ditado ou uma colagem que chega à janela que acabou de perder a Sessão não vai a lugar nenhum, e quem tem a Sessão é
  avisado (`testATextThatComesToTheWindowThatLostTheSessionIsTold`).
- O teclado abre com a Sessão uma vez, mas não por baixo de uma folha ou de um alerta, onde espera, nem com outro campo da
  janela em uso, como a busca da lista: o resto da palavra não é para a Máquina. Aí ele abre com um toque no terminal
  (`testTheKeyboardWaitsForWhatIsOverThePage`, `testTheTerminalLeavesTheKeyboardToAFieldInUse`). Escolher uma
  Máquina encerra a digitação na busca.
- No iPad, depois de girar, o sistema informa o teclado 17 pt abaixo de onde o desenha, e ele cobriria parte da faixa de teclas.
  O terminal então pede a vista do teclado de novo, o que corrige a medida sem fechá-lo, sem tirar o foco e sem soltar Ctrl ou
  Alt. Durante uma composição ou um ditado, só depois que acabam; pelo resultado de uma gravação, que o sistema às vezes não
  diz que não vem, espera até 10 s (`testATurnAsksForTheKeyboardAgain`,
  `testTheKeyboardOfTheIPadLeavesTheExtraKeysWhole`).
- "Ocultar teclado" tira o foco só do terminal. Um toque nele traz o teclado de volta, também quando o foco já estava ali com o
  teclado fechado ou quando o sistema recusou o primeiro pedido (`testATapBringsTheKeyboardThatIsClosed`).
- O alerta da colagem toma o foco, e o texto provisório digitado depois dela entra atrás dela na fila
  (`testACompositionUnderAQuestionComesAfterThePaste`). Recusado durante a verificação, o teclado o esquece
  (`testTheKeyboardHearsThatACompositionWasRefused`).
- O texto provisório do teclado sai antes da tecla, da colagem ou do texto solto seguinte. Se a janela, o foco ou a Sessão
  acabam antes, a perda dele também é avisada (`aCompositionLeavesOrIsMissed`). Quando o app encerra a composição, o teclado
  fica sabendo (`testTheKeyboardHearsThatACompositionEnded`).
- Perguntas de colagem aparecem uma por vez, na ordem (`eachQuestionHasItsTurn`; o alerta, em `testEachQuestionIsShown`).
  Com uma folha por cima, a pergunta espera a folha sair (`testAQuestionWaitsForTheSheetOverIt`).
- Texto solto guarda o lugar e a janela no momento em que é solto. As teclas seguintes esperam que ele carregue, até 5 s.
  Prazo, falha, perda de foco ou troca de janela o cancelam. Outros textos e colagens entram na fila, na ordem, também
  atrás da pergunta de uma colagem: quem recusa a primeira desiste do que veio depois, com aviso.
- Se a Sessão acaba com algo que ainda não tinha saído, também a escrita que a conexão segurava sem espaço, o painel do fim também diz: "O que você digitou ou colou por
  último pode não ter chegado." Desconectar e a saída com código zero fecham a página, sem esse aviso.
- [Estados e saídas](estados.md) diz, para cada estado e cada evento, o que sai, o que se descarta, o que a tela mostra e o
  que o VoiceOver fala, com um teste por célula (`SessionTableTests`).
- Ao trocar de janela, a conexão pode ainda ter a última escrita da janela anterior. Ela não volta atrás e sai antes de a nova
  escrever. **Uma escrita pode ser uma colagem inteira, sem teto**, e não só uma tecla. A janela nova mostra "Trazendo a
  sessão para esta janela…" em 0,5 s ou na primeira tecla e, depois de 10 s, oferece Desconectar. O app não encerra
  sozinho (`testTheWaitForTheSessionShows`).
- Uma janela por vez tem a Lease. Abrir uma Máquina cuja Sessão está em outra janela mostra "Sessão aberta em outra
  janela", com Mostrar e Trazer para cá. Se a janela que a tinha fecha, quem estiver esperando a recebe. Mostrar usa a
  regra de `ConnectionScenes`: nunca cria janela, e a página diz se o sistema recusar.
- Duas janelas que esperam a mesma identidade recebem uma resposta e uma Sessão só. A segunda conexão fecha antes de
  aparecer (`SessionWindowsTests`). Reconectar a uma Máquina que saiu da lista não abre nada.
- A vista nunca troca o foco durante uma atualização do SwiftUI: isso prendia o app em Reconectar. O teclado abre com a
  Sessão e fecha no fim dela, e a última saída continua à vista (`testReconnectAgainAndAgain`,
  `testEveryPanelDrawsUnderReadableOutput`).
- O tamanho vai ao emulador e à Máquina juntos, 250 ms depois da última mudança. O primeiro vai na hora.
- As faixas de verificação e de cópia não mudam esse tamanho: as linhas ficam e sobem por baixo delas
  (`testABannerDoesNotChangeTheSize`).
- A letra começa em 12 pt no tamanho de texto do sistema, até 20, e o acompanha. Depois que a pessoa escolhe, de 6 a 30,
  vale a escolha, e ⌘0 volta ao tamanho do sistema (`testTheLetterFollowsTheSystemUntilTheOwnerChooses`).
- A seleção tem duas alças, que andam letra por letra e atendem ao dedo em 44 pt (`testTheHandlesAnswerTheFinger`,
  `testKeysCopyPasteAndReturn`). Rolar na borda, escolher linhas inteiras e Compartilhar são da fatia Seleção longa.
- Copiar diz o que fez por 2 s, por cima do terminal (`testCopyingSaysWhatWasCopied`). Falha e descarte ficam 5 s. O que se
  perdeu ao sair do app ou da janela é dito a quem escreve em seguida (`testALossWaitsForTheReturn`).
- Com VoiceOver ligado, a janela que tem a Sessão e está à frente fala a saída em blocos, no máximo um por segundo e
  nunca por cima do anterior. O texto vem só da tela: o que se digita sem eco não é falado. A linha em que se digita
  espera o Return, e lendo para trás só se ouve "Nova saída", uma vez. Programas de tela inteira, como vim e tmux, não
  são falados: ali se lê a tela com o dedo (`testOutputIsSpokenOnlyToWhoListens`).
- iPhone deitado com o teclado na tela: a barra do topo some, e "Ocultar teclado", fixo no fim da faixa, a traz de volta.
- A Sessão cujo login termina com o app fora passa pela mesma verificação na volta (`testASessionThatOpensWhileOutIsCheckedToo`).
- A cada volta do fundo, nada do que se digita depois dela sai antes de a conexão responder àquela volta. O que a conexão já
  tinha ao sair do app, até uma colagem inteira, pode ter saído antes da resposta. Sair de novo cancela a verificação,
  e a resposta dela não vale mais (`testEachReturnHasItsOwnCheck`). O aviso aparece em 0,5 s ou na primeira tecla.
  Sem resposta em 10 s, é queda.
- A cópia da Máquina segue as [condições do Shell](../Shell/README.md#conditions-for-the-integration). O texto que espera
  um toque fica só em memória e não expira: some ao copiar, ao descartar, ao fechar a Sessão, ao remover a Máquina ou
  quando o app encerra. Só a mais recente de cada Sessão espera (`testALateCopyWaitsForATap`,
  `testALateCopyGoesWithTheSession`, `testACopyInSightIsWrittenAtOnce`).
- Colar usa o botão do sistema na faixa de teclas, o menu do toque longo, ⌘V e soltar texto. O menu ⋯ não tem Colar:
  falta provar num aparelho que ele não abriria o pedido de permissão.
- Tecla e giro que chegam depois de o shell terminar não prendem nada nem mudam o motivo do fim
  (`SessionLoginTests`, sobre o `SSHAccess` de produção).
- Cancelar a Aprovação volta a Máquinas, mesmo com outra Sessão aberta. Ao fechar a Sessão, a janela limpa a seleção e o
  foco. A aba que entra no lugar é da fatia Abas (`testApprovalIsGrantedOrCancelled`,
  `testClosingTheSessionLeavesNothingSelected` e, na lista do iPad,
  `testDisconnectClearsTheSelectedMachineInTheSidebar`).
- Saída zero e Desconectar fecham a Sessão. Os outros fins deixam a saída na tela, com o motivo embaixo.
- Terminal que não abriu tem página própria, com Tentar de novo e Voltar, e o app não repete sozinho: o comando pode ter sido
  executado. O que já estava aberto continua "Sessão encerrada".
- Se a Máquina encerra só o terminal, sem código (`eof` em `read()`, `channelEnded` ao abrir), a conexão continuava viva.
  Nenhum texto diz então que ela caiu (`testEachEndHasItsOwnWords`, `testEndingsSayWhatHappenedAndWhatToDo`).

Diferenças do Android que o proprietário vai homologar: a cópia da Máquina que chega com a Sessão fora da tela espera um
toque; identidade trocada não oferece Reconectar; a escolha de tmux nas opções ainda não tem efeito.

Título, aviso e campainha vindos da Máquina não aparecem em lugar nenhum: a página mostra só o nome da Máquina. Se um dia
aparecerem, serão texto simples, curto, de uma linha, sem controle nem troca de direção, e nunca link ou ação.

Ainda faltam: respostas do emulador a DA, DSR, CPR e DECRQM (P-175, fatia Respostas), com
[efeito em vim e tmux](../TerminalInput/README.md#open-integration-work); histórico depois de Reconectar
(P-060, Abas); tamanho em pixels no PTY, que Access não transporta; o resto de P-077, na fatia Seleção longa;
silenciar a saída falada e a ação Colar no terminal, na fatia "VoiceOver da Sessão: silenciar a saída e ação Colar".

Só o aparelho prova: que o UIKit entregue a rolagem do VoiceOver à página que está de saída, e com que frequência um teclado
real informa uma seleção dentro da composição. A proteção dos dois casos está no código (`testOnlyTheWindowWithTheSessionScrolls`,
`backspaceRespectsTheChoiceInAComposition`).

No simulador, `gaivota` responde a poucas palavras de um terminal inventado: `ola`, `linhas`, `aviso`, `tamanho`, `copiar`,
`ler`, `sair N` e `cair`. Nenhum comando roda. Ali a faixa de teclas ignora o teclado do Mac.

`ios/Scripts/project.sh` passa `-skipPackagePluginValidation`: SwiftTerm, fixado por revisão, usa um plugin de build que
grava a própria versão e gera uma tabela do terminal, e sem interface ninguém pode aprová-lo.

## Build boundary

Run `ios/Scripts/check.sh` from the checkout on a Mac with Xcode 26+, Python 3
and an installed iOS 26+ simulator runtime. Both scripts check the SHA-256 of
[the XcodeGen 2.49.1 archive](https://github.com/yonaskolb/XcodeGen/releases/tag/2.49.1)
before extraction. Project, plist and DerivedData are temporary. Nine local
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
  plist, application target, nine linked products and two test bundles in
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

GitHub-hosted macOS 26 runs Xcode 26.5 in parallel for iPhone and iPad. A draft pull
request asks for those Macs only with the `ios-full` label, and until then `macos` fails
saying so. Marking it ready or adding the label runs the same commit, without a push.
Main and a run started by hand always ask for them.

Each device has one to six jobs, such as `simulator (iPhone, 1)` and `simulator (iPhone, 2)`.
Linux decides before asking for a Mac: it reads the stored results, and divides the
classes by the time each one took (`TIMES` in `ios/Scripts/mac_results.py`). A new
class without a time counts as ten minutes if it drives the screen and ninety seconds
otherwise, and the summary of `directory` names it. As few jobs are asked for as keep
each one, build included, within 45 minutes, up to the `CAP` of the device. A class
that alone passes that, or a suite that the cap cannot keep within it, is a warning.
Every class belongs to exactly one job, and the first one also proves Release and the
Debug build. On the iPhone that first job alone compiles and runs the tests of
`TerminalInput`, and `macos` fails when they did not run. Their pass needs a result bundle
that shows tests that ran, and is reused while nothing they read changes. A Mac runs the missing classes of its own share and stores its own
results. A class with tests skipped on a device (`NOT_APPLICABLE`) stores a pass that
names them, and it is reused only while they are the ones declared. A skip that was not
declared, an absent test or a failure leaves no pass. A class that Linux did not expect to run, after a change of Xcode or of
simulator, still runs in its job, which may then take longer than expected. The
required check `macos` asks each planned job for its proof, by name, and fails when a
job is cancelled or absent, proves another commit, another division or another list of
classes, or when a class of either device lacks its result or media.

The check builds Release for generic iOS with signing disabled. It creates
one disposable simulator of each family and runs the hosted unit tests and
UI tests in Debug. Drafts select changed UI test classes when possible.
[Files](Files.md) describes the fallback and the full run on ready and main.
The unit tests measure the bundled font at 12 pt. For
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

Before creating each simulator, the check reserves an unused name and
records the UUID directly from simctl. Local reservations live in the work
directory. The EXIT trap and an independent
`always()` step use the same cleanup.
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

A full run logs 14 JPEG sheets (180 KiB each at most), individual PNGs
(320 KiB each at most) and seventeen MP4 recordings (3.9 MB each at most) in
collapsed groups. The recordings cover the sidebar, adding a Machine,
saving Seeds, moving a key, connecting and using a Session on each device, two windows at the same question,
leaving the manual list, removing a Machine, and a removal in the window beside an edit.
The iPhone also records the reset of the trust.
On both devices, Files records navigation and recovery in separate clips. A partial run
includes only the selected classes. The allowlist in `extract-sheets.py`
enumerates the expected names by class.
Each file uses 4096-character base64 chunks and its own SHA-256 digest. To extract them, use the numeric job IDs of every simulator job and a new directory.

```sh
for id in JOB_IDS; do gh run view --job "$id" --log; done | ios/Scripts/extract-sheets.py NEW_DIRECTORY
```

The extractor rejects missing, duplicate, oversized or corrupted sheets, and
never takes output paths from arbitrary attachment names.
