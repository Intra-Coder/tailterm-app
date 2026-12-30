# Controle da Tela remota

Fatia de alto risco. Todos os IDs continuam com aceite pendente. Somente ensaios controlados até R20, inclusive T40–T42. Este pacote não abre conexões nem recebe a senha VNC.

## Ligação com a tela

- Ao receber a primeira imagem, a visita cria um `ControlAttempt(screen:viewport:touchSlop:)` no ator principal. Esse objeto retém o `RemoteControl`, o `RemoteScreen` e a tarefa de envio da mesma tentativa. A cena conserva o objeto ao recriar a vista. Os callbacks capturam essa instância. Antes do primeiro quadro o ciclo de vida encerra o próprio RemoteScreen.
- Chamar `visit.handle(event)` no callback, na ordem de chegada. A operação devolve a contagem de controles sem tecla para aviso localizado e atualiza `visit.viewport` imediatamente. A contagem não detecta o que o receptor ignorou. O relógio de deduplicação é o do callback. Ao repassar eventos coletados antes, informar `at` em milissegundos monotônicos na mesma base durante toda a tentativa. Não registrar nem restaurar eventos, resultados, teclas ou texto.
- Ajustar `Viewport` ao tamanho útil em pontos depois da barra e da faixa de teclas. Descontar o teclado uma única vez (`needsPadding`). Desenhar com `offset` e `scale` da mesma vista que recebe os gestos. `position(of:)` dá o centro do pixel mesmo quando cortado pelo zoom. Enviar `resize` ao girar ou redimensionar e `frame` ao mudar a resolução remota. Só a segunda mudança reinicia o zoom. A versão atual de RFB negocia tamanho fixo.
- Encaminhar contatos identificados por `down`, `move`, `up` e `cancel`, com limiar do sistema. Para o botão primário do mouse ou trackpad usar `pointer: true`. Ignorar o secundário. Toque longo vira um clique ao soltar. Um segundo dedo transforma a vista localmente. Não instalar Voltar pela borda. A prioridade de gestos do sistema e o cursor são responsabilidades da tela.
- Usar `hover` para a posição local do ponteiro, `nil` na saída e `tick` com os segundos entre atualizações enquanto estiver na borda. A faixa de 24 pt, a velocidade linear até 600 pt/s e o teto de 100 ms por atualização (60 pt por eixo) são valores iniciais para medir no iPad. A pressão congela a vista até virar arrasto. Sem botão a Máquina não recebe movimento. Dois eixos podem andar ao mesmo tempo.
- Em `scroll`, passos positivos descem e negativos sobem. O adaptador normaliza o sinal do dispositivo e passa a posição no evento. Fora de um arrasto, os botões usam um passo sem posição no centro e a máscara volta a zero. Durante o arrasto, sem posição usa-se o último pixel do arrasto. Com posição explícita vale o pixel indicado. Cada passo restaura a máscara do arrasto e o fim solta o botão uma vez. Os dois dedos sobre o vidro nunca alimentam a roda.
- Roda contínua de trackpad usa `scrollPoints` em pontos já orientados. Cada 40 pt vira um passo. Acumular o resto com sinal, consumindo-o na inversão. O teto é de oito passos por callback, descartando o excesso inteiro e conservando só a fração. Marcar inércia com `inertia: true` para ignorá-la e enviar `scrollEnded` no fim da sequência para zerar o resto. Medir esses valores no iPad. A roda discreta continua em passos inteiros.
- Oferecer `zoom(by:around:)` e `pan(by:)` locais, sem exigir dois contatos, por trackpad, VoiceOver e Controle Assistivo. O fator é relativo ao zoom atual e o foco padrão é o centro. Deslocamentos em pontos movem a imagem. Mudanças de geometria, inclusive `resize` e nova resolução, cancelam contatos e soltam o arrasto no último pixel antes da alteração. Um quadro de tamanho idêntico preserva o gesto. As teclas já saem em pares no `keyDown`. O `keyUp` atrasado não repete a soltura.
- Traduzir UITextInput em `compose`, `mark`, `commit`, `finish`, `replace`, `delete` e `clear` ao ocultar o teclado. Como no Android, o intervalo sobre texto enviado representa um sufixo antes do cursor. O adaptador informa quantas teclas apagar pelos extremos desse intervalo. Na composição local, a unidade de exclusão é UTF-16 ou escalar, sempre retirando o escalar inteiro. Enviar Enter numérico e comum como `keyDown(.enter)`, ação do editor como `action`, botões da faixa como `control`. A camada nativa deve escolher uma via para o texto imprimível, sem duplicar insertText com eventos físicos. Atalhos Command, Ctrl e Option ficam de fora.
- Na perda de foco enviar `focusLost`. Tanto ele quanto `inactive` soltam o arrasto e descartam a composição. Como `clear`, preservam a janela de 50 ms para ecos de Enter. Ao inativar a cena, cobrir a imagem imediatamente e enviar `inactive`. Central de Controle, notificação e seletor não encerram a visita. Retomar com `active`. Somente fundo efetivo da própria cena usa `background`. A saída voluntária usa `leave`. Ao receber o evento terminal, enviar `closed` e descartar também as cópias da imagem na tela. Aguardar a limpeza da visita antes de iniciar outra tentativa, inclusive ao mudar a porta. Manter `PortPreference` só durante a visita. Cancelar ou reaplicar a mesma porta não reinicia a tentativa. PrivateRoute valida a porta ao conectar.

## Ditado, roda e ordem de envio

Apenas o emissor serial da tentativa espera em
[`RemoteScreen.admit`](../RemoteScreen/README.md). Ele agrupa na ordem original
as entradas produzidas durante a espera. A fila RFB tem 256 vagas. Lotes ainda
não admitidos, inclusive ditado sem limite de caracteres por confirmação,
consomem memória adicional proporcional à entrada pendente. Medir sob carga.
Não misturar `ControlResult.send()` manual com esse emissor. A admissão não
confirma que a Máquina recebeu o lote.

A cena observa `ControlAttempt` no ator principal com Observation.
Quem observa nunca chama `handle` de forma síncrona dentro do aviso.
Agendar a ação para depois do retorno e conferir se a tentativa ainda é a mesma.
`hasPendingInput` cobre a fila local e o lote até a confirmação da admissão.
Mostrar “Enviando…” só depois de 0,5 s de espera contínua. Cancelar o aviso
e seu temporizador assim que a espera acabar, inclusive ao sair.

`lastInputMayNotHaveReachedMachine` responde se parte da última entrada
pode não ter chegado à Máquina. Uma recusa já o ativa, inclusive antes de
conectar. Ao encerrar, inclui o restante local, lotes em admissão, transições
na fila RFB e escritas ainda sem sucesso no enlace. Cada tecla (pressão e
soltura), botão e passo da roda conta até a escrita concluir, mesmo que o
emissor ainda não tenha retomado no ator principal. O contador não contém
texto. A ausência dos avisos nunca significa “tudo enviado”.
A escrita concluída não prova recepção ou execução pela Máquina.

Ficam fora a senha, a composição local, controles sem tecla, movimentos que
a fila pode combinar e posições inválidas depois da classificação pelo motor,
pedidos de quadro e a soltura de limpeza gerada pela própria saída. Uma
recusa não se apaga com outro lote. Ler o indicador ao tratar `closed` e
antes de liberar a tentativa. Uma nova tentativa começa com ambos falsos.
Seguir as [ações de fim](../RemoteScreen/README.md#ações-depois-de-closed).

Rotação e janela dividida substituem só a vista. A cena mantém uma única tarefa
de [`next()`](../RemoteScreen/README.md) até `closed`, inclusive com senha pendente,
e é dona de `ControlAttempt` desde o primeiro quadro. Reusar o objeto e chamar `resize`, sem
cancelar a tarefa nem repetir texto. Zoom, teclado, composição, perda de foco
e cobertura da cena continuam locais enquanto a escrita aguarda. A soltura
remota de uma interrupção segue em ordem assim que houver espaço.
`leave` e `background` descartam o restante local, oferecem a última soltura
sem esperar e mandam fechar. Desde o primeiro quadro, toda saída voluntária usa
`leave`. Nenhuma ação da pessoa usa `cancelSending()`. Esse método
cancela o emissor e a tentativa durante a espera por vaga,
com fim `cancelled` sem ação da pessoa (“Conexão interrompida” e Voltar).
Depois de `closed`, ler o indicador e descartar o Controle. A cena conserva
a tentativa até [concluir a limpeza](../PrivateRoute/README.md#uma-visita).
Seguir os [textos dos fins](../RemoteScreen/README.md#textos-dos-fins).
Em `inputOverflow`, mostrar o aviso da última entrada só uma vez, mesmo com
o indicador ativo.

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
Não reproduzir nenhuma entrada na próxima.

| Prova da rodada 2 | Teste Linux |
| --- | --- |
| Deduplicação após limpeza e perda de foco | `clearKeepsEnterEchoWindow` |
| Centro, último pixel e posição explícita da roda | `wheelPreservesButtonAndPosition` |
| Botão e tecla na rotação ou mudança de resolução | `layoutReleasesDragAndKeepsKeyPaired` |
| Borda, resto, inércia, teto e acesso sem pinça | `lateTickHasBoundedTravel`, `continuousWheelUsesSignedRemainderAndCap`, `localZoomAndPanNeedNoContacts` |
| Ditado, recriação, Enter, zoom e ajuste ao teclado | `rotationKeepsAttemptSendingAndCallbacksResponsive` |
| Interrupções com escritor bloqueado | `focusDuringAdmissionReleasesEverything`, `cancellingAttemptSenderEndsWithoutRetry` |

As [mutações](../RemoteScreen/mutations.py) cobrem os dois pacotes.
Falta validar no Mac e no aparelho o receptor, ditado e rotação reais,
recuperação da composição pelo UITextInput, a faixa de teclas, o rótulo
e ações acessíveis da imagem, cursor do iPad, foco e ciclos de cada cena.

`slowWriterReceivesCompleteCommits` compara os pacotes de 150, 1.000 e 150
caracteres consecutivos. `laterInputFollowsDictation` verifica Enter, toque,
arrasto e soltura. `interruptedDictationDropsRemainder` interrompe com o
escritor parado e `wheelBurstUsesSameAdmission` cobre 300 passos.
`overflowOrLossIsExplicit` força o excesso pela operação antiga `send`.

## Diferenças e limites

- O design acrescenta o deslocamento local pela borda com ponteiro. O dedo mantém o comportamento de RemoteGestureMapper. Na rotação a tentativa, o centro, o zoom relativo e a composição sobrevivem mesmo se a vista for recriada, desde que a cena retenha o Controle. No Android o enquadramento depende do `remember` local.
- Uma roda durante um arrasto mantém o bit esquerdo. O Android manda máscara zero após cada passo, o que soltaria o arrasto antes do fim. A soltura única vale na saída do Controle. No fundo e na saída, RemoteScreen pode invalidar a fila antes de escrever a soltura no enlace. Não há confirmação de escrita nem escoamento antes de fechar. Após uma perda já comunicada não se escreve no canal morto.
- O Android ignora controles sem tecla. Aqui a contagem sinaliza as omissões e os demais escalares seguem na ordem. A deduplicação de teclas especiais ocorre antes de alterar a composição local. O Android só a faz ao emitir a tecla remota. O limite de 64 é compartilhado por término de composição e substituição no mesmo evento, mesmo quando o Kotlin aplicaria dois limites separados.
- O servidor de teste usa acesso interno só para construir o enlace e disparar o ciclo de RFB. A aplicação não ganha acesso a um transporte arbitrário. Nenhuma conexão real é feita.

```sh
swift test --package-path ios/Packages/RemoteControl -j 2 \
  -Xswiftc -strict-concurrency=complete -Xswiftc -warnings-as-errors
```

## Mapa de aceite

| ID | Design | Prova no Linux | Falta no Mac ou aparelho |
| --- | --- | --- | --- |
| P-162 | A8, C2 | `fitsAndMaps`, `extremeRoundTrips`, `zoomPanAndResize`, `keyboardInsetOnlyOnce`, `keyboardAndFrameChanges` | Conferir desenho e pixel no receptor, rotação e teclados flutuante e dividido. |
| P-163 | C2 | `tapsAndSlop`, `pointerEdgeAndFrozenClick` | Medir limiar nativo, toque longo e clique de trackpad. |
| P-164 | C2, C3 | `dragAndClamp`, `interruptedDragReleasesOnce`, `stationaryPointerDragAtEdge`, `exitStopsEdgePan` | Arrastar sem Voltar, conferir soltura no receptor, Dock e menus. |
| P-165 | C2, C3 | `pinchAndExtraFingers`, `localPanAndRemoteWheel` | Reconhecedores simultâneos, prioridade da borda e cancelamento pelo sistema. |
| P-166 | C2 | `localPanAndRemoteWheel`, `pointerEdgeAndFrozenClick` | Roda e trackpad no iPad, direção, velocidade e alvos dos botões. |
| P-167 | A8, S6 | `composingAndCommit`, `rotationFocusAndRetry`, `redactedDiagnostics` | Foco e captura nativos, ocultação, sem sugestões, aprendizagem nem preenchimento. Conferir separação do campo de senha e miniaturas. |
| P-168 | §4.3 | `unicodeAndControls`, `lineBreaks`, `specialKeys` | Teclado físico, teclado numérico e interpretação de Unicode na Máquina. |
| P-169 | A8 | `composingAndCommit`, `autocorrectionAndRegions`, `rotationFocusAndRetry` | Conferir intervalos de UITextInput, autocorreção e composição real durante rotação. |
| P-170 | §4.3 | `localDeleteAndSurrogates`, `boundedDeletions`, `duplicateWindowAndRepeats`, `duplicateDoesNotConsumeNextRepeat` | Repetição e callbacks simultâneos em cada teclado. |
| P-171 | C2 | `visibleControlsAndEnter`, `specialKeys` | Faixa rolável, Apagar e Enter fixos, VoiceOver e alvos de 44 pt. |
| P-172 | C2, T33 | `blockedWriterKeepsTransitions`, `overflowOrLossIsExplicit` | Ordem e latência no receptor, queda e consumo de memória com carga real. |
| P-173 | A8, C3, S1, S6 | `inactiveAndEndedAttempts`, `rotationFocusAndRetry`, `interruptedDragReleasesOnce` | Testar ciclo de cada cena, tema, notificação, seletor, Central de Controle, fundo e Voltar. |
| P-174 | S1, S6, T31–T33 | `inactiveAndEndedAttempts`, `overflowOrLossIsExplicit`, `rotationFocusAndRetry`, `lateResultStaysWithItsAttempt`, `visitPort` | Capturar cada estado e motivo de fim, repetir sem quadro, senha ou teclado anterior. |

S1 inclui os títulos da seção 12 do design. S6 e T32 exigem senha limpa em rotação, erro, saída, fundo e miniatura. A autenticação, a revogação do quadro e a causa terminal são de RemoteScreen. As provas de rota e de privacidade da cena exigem integração e T20, T31–T33 no aparelho.

## Correspondência com o Android

Cada linha refere-se a um teste em `core/src/test/kotlin/tech/intrador/tailterm/remoteinput`. Os casos Swift agrupam os mesmos vetores por comportamento. Um `String` Swift só fornece escalares válidos, por isso o substituto isolado e o número acima de U+10FFFF de `controlCharactersMapToSpecialKeysOrAreSkipped` não entram pela interface. Os controles sem tecla são contados.

### RemoteViewportTest

| Kotlin | Swift |
| --- | --- |
| `fitShowsTheWholeFrameCentredInPortraitAndLandscape` | `fitsAndMaps` |
| `mapsScreenPointsToExactFramebufferPixels` | `fitsAndMaps` |
| `ignoresTouchOutsideTheImage` | `fitsAndMaps` |
| `clampsPixelsForADragThatLeavesTheImage` | `fitsAndMaps` |
| `pinchZoomsAroundTheFocusWithoutMovingThePointUnderIt` | `zoomPanAndResize` |
| `zoomIsClampedBetweenFitAndMaximum` | `zoomPanAndResize` |
| `panMovesTheImageAndStopsAtItsEdges` | `zoomPanAndResize` |
| `aSmallerImageStaysCentredOnTheAxisItDoesNotFill` | `fitsAndMaps` |
| `resizingKeepsUnzoomedViewFittedAndCentredForRotation` | `zoomPanAndResize` |
| `resizingKeepsZoomAndTheCentrePointWhileTheKeyboardShrinksTheView` | `zoomPanAndResize` |

### RemoteInsetsTest

| Kotlin | Swift |
| --- | --- |
| `noKeyboardNeedsNoPadding` | `keyboardInsetOnlyOnce` |
| `edgeToEdgeWindowThatDidNotShrinkNeedsImePadding` | `keyboardInsetOnlyOnce` |
| `windowAlreadyResizedByAdjustResizeDoesNotNeedDoublePadding` | `keyboardInsetOnlyOnce` |
| `missingMeasurementsFailClosed` | `keyboardInsetOnlyOnce` |

### RemotePortTest

| Kotlin | Swift |
| --- | --- |
| `theDefaultPortIsStandardsVnc` | `visitPort` |
| `acceptsPortsInOneTo65535` | `visitPort` |
| `rejectsOutOfRangeNonDecimalAndEmptyText` | `visitPort` |
| `validatesIntegerPorts` | `visitPort` |

### RemoteGestureMapperTest

| Kotlin | Swift |
| --- | --- |
| `aTapInsideTheImageIsAClickAtTheMappedPixel` | `tapsAndSlop` |
| `aTapOutsideTheImageIsIgnored` | `tapsAndSlop` |
| `movementWithinTouchSlopIsStillATap` | `tapsAndSlop` |
| `oneFingerDragPressesMovesAndReleasesTheLeftButton` | `dragAndClamp` |
| `aDragStartingOutsideTheImageIsIgnored` | `tapsAndSlop` |
| `aDragLeavingTheImageClampsToItsBorder` | `dragAndClamp` |
| `cancellingADragReleasesTheHeldButton` | `interruptedDragReleasesOnce` |
| `pinchZoomsAroundTheMidpointWithoutSendingRemoteButtons` | `pinchAndExtraFingers` |
| `twoFingerDragPansTheImageLocallyWithoutSendingRemoteButtons` | `localPanAndRemoteWheel` |
| `liftingOnePinchFingerDoesNotBecomeATap` | `pinchAndExtraFingers` |
| `aSecondFingerReleasesADragBeforeStartingTheTransform` | `pinchAndExtraFingers` |
| `scrollSendsWheelButtonStepsAtTheMappedPoint` | `localPanAndRemoteWheel` |
| `inactiveMapperSendsAndTransformsNothing` | `inactiveAndEndedAttempts` |
| `withTheKeyboardOpenTheWholeFrameFitsAboveItAndATapMapsToTheImage` | `keyboardAndFrameChanges` |
| `aTapWithZoomPanAndKeyboardOpenMapsToTheRightFramePixel` | `keyboardAndFrameChanges` |
| `mapsALongTapFarFromTheOrigin` | `tapsAndSlop` |

### RemoteKeyboardTest

| Kotlin | Swift |
| --- | --- |
| `printableAsciiAndLatin1UseTheirOwnKeysyms` | `unicodeAndControls` |
| `otherUnicodeCodePointsUseTheX11UnicodeKeysymRange` | `unicodeAndControls` |
| `controlCharactersMapToSpecialKeysOrAreSkipped` | `unicodeAndControls` |
| `typeTextSendsPressAndReleaseForEveryCodePointInOrder` | `unicodeAndControls` |
| `typeTextNormalizesCrLfAndCrToASingleReturn` | `lineBreaks` |
| `specialKeysSendTheirKeysymDownAndUp` | `specialKeys` |
| `inactiveKeyboardSendsNothing` | `rotationFocusAndRetry` |

### RemoteImeInputTest

| Kotlin | Swift |
| --- | --- |
| `committedTextIsSentOnceAndComposingTextIsHeldUntilCommit` | `composingAndCommit` |
| `finishingCompositionCommitsThePendingTextOnce` | `composingAndCommit` |
| `commitReplacesPendingCompositionWithoutDuplicatingIt` | `composingAndCommit` |
| `deletingInsideACompositionDoesNotSendBackspaceUntilTheCompositionIsGone` | `composingAndCommit` |
| `backspaceWithAnEmptyLocalBufferStillSendsBackspace` | `localDeleteAndSurrogates` |
| `deletingAfterTheCursorSendsDeleteAndIgnoresNegativeLengths` | `localDeleteAndSurrogates` |
| `codePointDeletionHandlesSurrogatePairsInComposition` | `localDeleteAndSurrogates` |
| `editorActionSendsOneEnterTap` | `visibleControlsAndEnter` |
| `keyEventsSendOneTapOnDownAndIgnoreUp` | `specialKeys` |
| `enterFromEditorActionOrKeyEventCommitsPendingCompositionFirst` | `visibleControlsAndEnter` |
| `keyEventBackspaceDeletesCompositionBeforeRemoteBackspace` | `localDeleteAndSurrogates` |
| `twoImePathsForTheSameEnterSendOnlyOneEnter` | `duplicateWindowAndRepeats` |
| `twoImePathsForTheSameBackspaceSendOnlyOneBackspace` | `duplicateWindowAndRepeats` |
| `repeatedDeletesFromTheSameImePathAreNeverSuppressed` | `duplicateWindowAndRepeats` |
| `committedTextWithCrLfSendsOneEnterPerLineBreak` | `lineBreaks` |
| `finishingCompositionWithCrLfSendsOneEnterPerLineBreak` | `lineBreaks` |
| `partialCompositionSendsOnlyItsFinalCommittedTextOnce` | `composingAndCommit` |
| `setComposingRegionFinishesPendingCompositionOnceAndDoesNotResendItsText` | `autocorrectionAndRegions` |
| `replacingAMarkedSentRegionDeletesTheOldLettersBeforeTheNewText` | `autocorrectionAndRegions` |
| `replaceTextFinishesCompositionDeletesItsRangeAndCommitsText` | `autocorrectionAndRegions` |
| `replaceTextAfterPendingCompositionDoesNotDuplicateTheCommittedReplacement` | `autocorrectionAndRegions` |
| `keyEventBackspaceDeletesAWholeSurrogatePair` | `localDeleteAndSurrogates` |
| `surroundingDeleteDoesNotSplitASurrogatePair` | `localDeleteAndSurrogates` |
| `surroundingDeleteWithHugeCountsIsBoundedPerCall` | `boundedDeletions` |
| `visibleEnterAndBackspaceUseTheSameCompositionSemanticsAsTheIme` | `visibleControlsAndEnter` |
| `inactiveRouterSendsNothing` | `rotationFocusAndRetry` |
