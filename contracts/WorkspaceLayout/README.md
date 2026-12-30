# Painéis no Linux

Este contrato cobre decisões em memória. Todos os IDs continuam com aceite pendente.
Os testes importam a interface pública de [WorkspaceLayout](../../ios/Packages/WorkspaceLayout).

```sh
swift test --package-path ios/Packages/WorkspaceLayout -j 2 \
  -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```

## Como integrar (§13 do design)

### Janela e lateral

- A cena mantém um `Workspace` por janela. A rota determina o centro e o
  destino de Voltar. `selection` e `focus` são lembranças da cena, que decide
  quando atualizá-las ou restaurá-las. Não substituem a rota.
- A cena fornece a classe compacta, a largura útil antes das margens de 8 pt
  de cada lado do terminal e a altura da janela inteira. A altura de
  `WindowMetrics` inclui o espaço ocupado por teclado, barra do topo e teclas
  extras. Só a medição de linhas da grade desconta essas áreas. Informar em
  pontos o avanço da célula e as larguras que os painéis ocupariam, mesmo
  recolhidos. Medidas ausentes ou inválidas dão pilha sem apagar a escolha
  da lateral nem substituir o último tamanho válido.
- Em Máquinas a sobreposição começa aberta. A tela chama `openSidebar()`
  para abrir e `closeSidebar()` ao tocar fora, pressionar Esc, usar o botão
  de fechar ou selecionar um destino para o centro, mesmo a Sessão atual.
  Ao selecionar, atribuir a rota e depois fechar a sobreposição.
- Buscar, expandir Offline, abrir menu ou folha e apenas trocar de rota
  não descartam uma abertura explícita. Mudar o tamanho da janela restaura
  o padrão. O fechamento explícito vale até mudar o tamanho ou a rota.
  Voltar a Máquinas reabre a lateral. O botão para reabrir deve permanecer
  acessível. `closeSidebar()` não oculta a lateral fixa. A possibilidade
  de o sistema ocultá-la continua pendente na integração.
- Com Arquivos aberto a partir da Sessão, ceder primeiro o espaço da lateral.
  Só manter as três áreas com 80 colunas inteiras. Com menos de 60 mesmo sem
  a lateral, Arquivos substitui o terminal. Partindo de Máquinas, não há
  terminal ao lado. `terminalColumns == nil` não pede redimensionamento.

### Faixa do sistema

A cena desenha uma faixa única em toda a largura e fornece a `lightSystemIcons`
a rota, a lateral calculada e a presença de imagem em tela cheia. A sobreposição
começa abaixo da faixa. Com lateral fixa ou Arquivos ao lado, a superfície
do tema cobre a faixa e o terminal começa abaixo. No tema claro, os ícones
só ficam claros sobre uma imagem em tela cheia ou em Sessão sem lateral fixa.
Em Máquinas, Arquivos cobrindo o terminal e Tela remota valem os ícones escuros
do tema claro. No tema escuro os ícones são sempre claros.

### Navegação e Sessões

- Máquinas de consulta e Teclas extras são folhas nas duas larguras. A tela
  mantém a rota, a disposição e a grade e informa `handledByScreen: true`
  enquanto a folha tratar Voltar. O mesmo vale para histórico ou rascunho.
- Consultar `back(.preview)` para a prévia. Ao soltar, passar a rota inicial
  a `.released(from:)` e reavaliar `handledByScreen`. Aplicar somente o destino
  final. `.screen` delega à tela, `.system` ao sistema e `.stay` não navega.
  Uma troca de Sessão conserva a tela, outra visita a Arquivos muda a tela.
- Atribuir `.remoteScreen(visit:)` ao mesmo `Workspace` para guardar o centro
  anterior, inclusive a visita e a origem de Arquivos. A borda não tem prévia
  nem saída, mesmo com tratamento local. O botão usa `back(.button)`.
  Iniciar a janela diretamente em Tela remota dá Máquinas como origem.
- O registro do app mantém a aba de uma Sessão encerrada disponível para
  Reconectar. Só quando retirar a aba, avisa **cada** janela com
  `sessionClosed(_:next:nextOnSameMachine:)`. Fornece a última aba restante
  e a última da mesma Máquina da aba removida, ou `nil` para cada ausência.
  A primeira substitui a Sessão no centro, a segunda substitui a origem de
  Arquivos. Sem substituta, o centro ou a origem passa a Máquinas. Arquivos
  mantém a visita. Isso também vale sob Tela remota. A cena e os respectivos
  módulos conservam pasta, rolagem, texto e recursos vivos.
- Manter um `TerminalResize` por Sessão com a grade vigente. Fornecer a grade
  medida a cada mudança e `settled: true` no fim. Só o retorno diferente de
  `nil` pede envio à Máquina. O integrador detecta o fim do gesto, mede linhas
  e guarda o pedido até o envio ter sucesso para poder repetir se falhar.

## Evidências e limites

| ID ou origem | Design | Testes no Linux | Falta em Mac ou aparelho |
|---|---|---|---|
| P-003 · `Theme.kt`, `UiPalette.kt`, `UiPaletteTest.kt`, `MainActivity.kt` | §5, §7, §13, F5 | `androidPaletteValues` verifica 35 cores por tema e `iconsFollowTheSystemBarSurface` confere os ícones por rota, lateral e imagem. `paletteContrast` mede os 172 pares Android nas duas paletas, ≥4,5 para texto e ≥3 para ícones e contornos de controles. | Mac para conferir tema do sistema, barras, fontes, espaçamento e renderização. A paleta própria do terminal cabe a Shell. |
| P-006 · `MainActivity.kt` | §1.1–1.2, §13, A4 | `backRestoresOrigin`, `filesFromMachinesHaveNoTerminal` e `settingsSheetsLeaveTheCenterIntact` cobrem as origens e as folhas. `remoteScreenRestoresTheWholeRouteOnlyByButton` confere a saída explícita. | Mac para integrar folhas, histórico e confirmação de descarte. Aparelho para conferir continuidade da Sessão e foco real. |
| P-006 · fechamento da aba | §13, A4 | `closedSessionIsReplacedOnlyWhenItsTabGoesAway`, `noRemainingTabForTheOrigin` e `filesLoseOnlyTheirTerminalWhenTheLastMatchingTabCloses` verificam substituição no centro, em Arquivos e sob Tela remota. | Integrar o registro de Sessões e verificar Reconectar, fechamento e notificação de todas as janelas. |
| P-007 · `ScreenTransitions.kt` | §4.1, §4.3, §7, A4 | `backRechecksAtRelease` e `remoteScreenRestoresTheWholeRouteOnlyByButton` cobrem cancelamento, troca de tela ou visita, prioridade da tela na soltura e borda bloqueada em Tela remota. | Mac para transição e movimento reduzido. Aparelho para gesto de borda, prévia, cancelamento e toque durante a transição. |
| Adaptação de janela do iOS | §2.1–2.2, A2, A3, A6 | `wholeColumnsDecidePlacement`, `designWidths`, `measuredPanelWidthsAndNavigation`, `compactWinsEvenWhenBothPanesFit` e `invalidMeasurements` cobrem 59/60, 79/80, as cinco janelas e a pilha. | Mac para medir JetBrains Mono 12, divisórias e margens reais, conferir 320/375/500 pt sem cortes e capturar as três áreas. |
| Estado da janela do iOS | §2.2–2.3, A4, A7 | `explicitSidebarLastsUntilWindowResize` e `roundTripPreservesNavigation` conferem a abertura, a rota, a seleção, o foco e os IDs. | Mac para conferir botões e abas sob os controles da janela. Aparelho para girar, arrastar e preservar pasta, rolagem, texto não salvo e foco. |
| Lateral sobreposta | §13, A4, A7 | `dismissAndReopenOverlay`, `deliberateOpeningSurvivesNavigationAndFocusChanges`, `machinesRemembersDismissalUntilRouteOrSizeChanges` e `invalidSampleCannotChangeOverlayChoice` verificam abrir, fechar, reabrir e ignorar amostras inválidas. | Conferir acionamentos reais, Esc, busca, menu, Offline, teclado, foco e VoiceOver na tela integrada. |
| Grade da Sessão | §2.3, A5 | `oneFinalGridPerResize` ignora amostras intermediárias, repetições e dimensões inválidas. Também detecta mudança só de linhas. | Mac para integrar o fim do arrasto. Aparelho e Máquina de teste para contar os envios ao terminal real. |

### Exemplos de §2.1

Avanço de 7,2 pt, lateral de 280 pt e painel de 360 pt. Os números são as
colunas visíveis após a decisão automática em largura regular.

| Largura útil | Sessão | Sessão com Arquivos | Lateral com Arquivos |
|---:|---:|---:|---|
| 744 | 101 | terminal coberto | sobreposta |
| 834 | 113 | 63 | sobreposta |
| 1133 | 116 | 105 | sobreposta |
| 1194 | 124 | 113 | sobreposta |
| 1366 | 148 | 98 | fixa |
