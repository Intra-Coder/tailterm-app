# Editor de texto

Fatia Linux de alto risco. Não há tela neste pacote e nenhum ID recebe declaração de paridade. Os testes usam uma Máquina controlável, o ator de [Drafts](../Drafts) com armazenamento em memória e relógio manual. Os dados são sintéticos.

## Integração

1. A composição cria um `EditorVisit` por visita de Arquivos com a época do cadastro, o único `DraftStore` da instalação, um leitor e a ação de Salvar. Repassa a divergência da visita inclusive ociosa a `identityChanged()`. Uma divergência recebida na leitura ou no envio também bloqueia toda a visita. O adaptador autenticado interrompe o transporte e as operações. A troca de layout conserva o mesmo ator.
2. Em `open`, passar caminho original e destino resolvido absolutos em bytes, tamanho listado do arquivo ou do alvo, se conhecido, e ID da cena. O registro do processo reserva ambos os caminhos antes da primeira leitura. `focus` pede trazer a primeira cena à frente. `refused` mantém a pasta. Em `opened` o ator também pode expor uma falha de leitura. `open` só devolve o ator depois da resposta da Máquina. Para poder fechar antes disso, usar `begin`, que reserva os caminhos e devolve o ator na hora, e depois `load()`. `retryRead` usa o caminho original. Cabe ao leitor restabelecer o enlace quando necessário, independentemente da listagem.
3. `TextReader.read` chama `begin` com o tamanho do arquivo aberto, `append` a cada bloco e devolve a `Version` dos bytes lidos, com tamanho real, segundos opcionais e SHA-256. Fechar o handle inclusive no erro. O adaptador é responsável pela origem dessa versão. O Editor verifica contagem e formato, decodifica uma única vez e não usa igualdade Unicode canônica para decidir se perdeu uma edição. Passar a `replace` intervalos UTF-16 em ordem decrescente. A prévia consome `state.text`, que também permite copiar sem o pacote acessar a área de transferência.
4. `inactive` força gravação. Antes de encerrar sem escolha, aguardar `endVisit` e conferir `closed`. Se a cópia falhou, o ator preserva o texto e a posse. A tela só pode afirmar que o texto está guardado em dois casos: com `durable` verdadeiro, ou na pergunta de sair com `loss.editorText` falso. Interrupção abrupta pode perder o último intervalo, conforme [ADR 0003](../../docs/adr/0003-keep-unsaved-editor-drafts-on-the-phone.md). `requestClose` interrompe a leitura da Máquina e abre a escolha de saída se há uma edição que a Máquina não tem, mesmo guardada neste aparelho. Com cópias em disputa, só pergunta se o texto em edição não está em nenhuma delas. Durante uma conferência interrompida, texto guardado sai sem pergunta. `dismiss` continua editando. A saída durante publicação preserva a tentativa, inclusive se o dono desistir da edição.
5. A implementação de `EditorSaver.save` pertence a Salvar. Ela recebe caminho, destino, geração e edição imutável. Usar `edit.base` mesmo depois de recuperar, e `edit.fileBytes` para tamanho, hash e conteúdo. Salvar revalida destino, versão e admissão, confirma qualquer sobrescrita com a pessoa e conclui a tentativa em Drafts antes de devolver a versão. Não há parâmetro de sobrescrita. A recusa `conflict` deixa escolher recarregar ou continuar editando. O próximo Salvar volta à pergunta sem reenviar. Somente com a pergunta aberta, `resolveConflict(_:)` entrega a intenção `resolveConflict` a Salvar, com a revisão atual. Essa intenção pede a decisão e não autoriza a sobrescrita. A confirmação, a prova vinculada e a verificação de publicação ficam com Salvar.
6. Antes da marca de publicação, Salvar conclui localmente o não envio e pode devolver `dropped` sem travar o arquivo. Após a marca, devolve `unknown` e conserva a referência, mesmo quando também sinaliza divergência. O Editor consulta o inventário dos dois caminhos e oferece `inventory()` da Máquina a Arquivos com o editor fechado. A composição apresenta a faixa de origem desconhecida só uma vez por visita e mantém a lista em Ajustes. Em perda definitiva, Ajustes usa `requestDiscard` e `discardUnreadable` de Drafts com confirmação e inventário revalidado. A perda temporária não oferece descarte.
7. Chamar `retryDraft` após recuperar a chave, descartar ou verificar. O Editor drena a fila local, relê Drafts e guarda o texto antes de consultar a Máquina. O relógio, `inactive` e `endVisit` continuam trabalhando durante a leitura remota. O retorno de uma visita encerrada é ignorado. `readError` relata a leitura da Máquina e `draftError` relata a cópia local. A verificação pode mudar só a base de uma cópia já gravada. Quando a tentativa conhecida desaparece, o Editor também compara o hash enviado com a nova leitura. Um terceiro conteúdo mantém a base e abre conflito por tamanho ou SHA, sem usar os segundos como prova de mudança. A confirmação de abandono pertence a Salvar e fica fora dessa inferência.

### Inspeção e confirmação de cópias

- Ler `state.copies` em qualquer ordem para comparar ou copiar o texto integral. `state.memory` expõe a edição em curso, inclusive base, formato e revisão. O rótulo de uma cópia não pode indicar qual é mais recente pela revisão. Durante o exame, a edição pode prosseguir sem garantia de gravação até começar a confirmação de uma cópia guardada. `deferChoice()` mostra a Máquina só para leitura e `resumeChoice()` volta à edição. Cancelar a confirmação não chama `choose`.
- **A escolha apaga em definitivo as outras cópias deste arquivo neste aparelho.** Se uma cópia guardada for a escolhida, o texto em edição que não está em nenhuma cópia também se perde. A tela avisa os dois antes de confirmar, com os [textos da confirmação](#textos-da-confirmação).
- **Só a confirmação** chama `choose(_:)`, com a pergunta que `state.question(choosing:)` devolveu quando o aviso abriu. Ela segue as regras de [Perguntas e respostas](#perguntas-e-respostas). Se as cópias ou o texto em edição mudaram, ou se a mesma confirmação chegar duas vezes, a resposta é `changed` e nenhuma cópia é apagada. Com uma ou mais cópias, `reconcile` confere o conjunto exato, devolve uma abertura nova e mantém a tentativa de publicação. Textos idênticos sem pendência dispensam pergunta. Duas tentativas de publicação distintas exigem verificação. `state.choice` distingue escolha necessária, adiamento, mudança do conjunto, falha e necessidade de verificar. Uma mudança exige examinar as referências novamente.
- Uma continuação usa `keeping:continuation:` apenas se o registro de origem, texto anterior, revisão e formato conferem. Se só a base mudou, vale a base que Drafts devolveu. Uma edição independente usa `using:` com o `Edit` integral, inclusive com uma só cópia guardada. A tentativa transferida continua bloqueando o envio, mas não empresta sua base ao texto escolhido. Após uma falha de exclusão, o texto passa a continuar a cópia que a escolha gravou, conforme [Resultado da escolha](#resultado-da-escolha). A repetição usa as referências relidas e `keeping:`.
- A escolha renova a referência da tentativa. Salvar deve consultar o inventário novo e usar a base da edição carregada. Uma referência antiga não comprova o resultado da edição escolhida. O Editor mantém a obrigação de comparar mesmo depois de trocar a referência.

### Ciclo da verificação de publicação

Há duas autoridades com vidas distintas. Drafts guarda a tentativa marcada, inclusive com o editor fechado. `verification` é a referência do Editor à tentativa do próprio caminho durante a conciliação. Um erro do último Salvar não representa essa referência. Enquanto ela existir, `state.needsDraftRetry` indica o bloqueio e a ação `retryDraft()`, mesmo sem `saveError`. Salvar, Salvar e fechar e o envio para resolver conflito ficam indisponíveis. A edição, a cópia e o diário local continuam disponíveis.

| Transição | Quem mantém ou encerra a referência | Efeito observável |
|---|---|---|
| Abrir ou reabrir | O novo ator começa sem referência local e consulta Drafts. Uma tentativa marcada ainda no inventário impede envio por `pending`. | A leitura da Máquina é obrigatória para editar. Verificar com Salvar e chamar `retryDraft()` depois da conclusão. |
| Salvar com resultado incerto | Salvar mantém a tentativa em Drafts. O Editor consulta o inventário e expõe `unknown`. | O bloqueio por pendência também vale nos outros caminhos para o destino. |
| Começar `retryDraft()` | Antes de atualizar o inventário, o Editor retém a tentativa marcada já conhecida do próprio caminho. Uma repetição sem nova tentativa preserva a anterior. | A releitura local pode renovar a geração e a base. Uma cópia ausente por si só não prova publicação. O sinal de conferência independe da referência, do inventário e do último erro. |
| Ainda pendente, geração indisponível ou leitura remota falhou | O Editor mantém o sinal de conferência e, enquanto não houver abandono, a referência da tentativa aplicável à edição atual. Digitar, perder atividade, escolher uma cópia ou receber um erro não conclui a verificação. | Consultar `pending`, `draftError`, `copies` e `readError`. Corrigir o impedimento e repetir `retryDraft()` depois de `refreshing` voltar a falso. |
| Geração válida, tentativa encerrada e leitura remota boa | O Editor encerra a referência após a comparação. A nova base vale, inclusive para edições posteriores, se a edição continuar a própria tentativa e uma destas condições ocorrer: Drafts registrou a publicação confirmada; ou a tentativa terminou em recusa e a leitura da Máquina tem exatamente os bytes enviados, pelo SHA-256, seja quem for que os gravou. A segunda não vale após abandono nem para edição de outra origem. Depois de reabrir, vale se a nova abertura ainda encontrou a tentativa pendente, e não vale se a tentativa já tinha sido consumida. A adoção não dispensa Salvar de revalidar destino e versão. | Texto divergente da base por tamanho ou hash exige conflito. O texto posterior fica no diário. Sem alteração, retirar a cópia. |
| Salvar confirmado | O sucesso substitui qualquer verificação anterior antes de atualizar a base e o diário. | Sem edição posterior, Salvo e nenhuma cópia, salvo se o aviso do envio de outra abertura chegou durante este: aí uma cópia fica até a próxima leitura, conforme [Posse da cópia](#posse-da-cópia). Com edição posterior, usar a versão recém-publicada. |
| Abandonar verificação | A confirmação pertence a Salvar. `abandonVerification(_:)` remove a referência, mantém o sinal e registra a intenção até a próxima comparação válida, inclusive se a rede cair. Não compara o hash enviado. | O inventário continua valendo. Abandonar não é autorização de sobrescrita. |
| Descartar o recuperado ou recarregar | O Editor sempre relê Drafts antes de remover e só remove a cópia desta edição, conforme [Posse da cópia](#posse-da-cópia). Sem cópia guardada, ou depois de remover a própria com sucesso, encerra a verificação e adota a leitura. | A edição seguinte parte da Máquina. Um hash anterior não autoriza salvar sobre outra versão. Se a cópia não puder ser lida ou removida, o texto e a cópia ficam e `reloadError` informa por que Recarregar foi recusado. A leitura feita vale: voltar ao conteúdo antigo da Máquina ainda é uma edição. Repetir `retryDraft()` reabre a pergunta se o conflito continuar. Uma cópia que a pessoa ainda não viu fica no disco e aparece em `copies`, com `reloadError == .reconciliationRequired`. Escolher uma cópia, ou descartar o recuperado com sucesso, limpa `reloadError`. |
| Sair e fechar | `endVisit` exige cópia durável se há edição ou entrada local em verificação. Um editor sem entrada local acompanha mudanças da Máquina e pode fechar mesmo após queda na conferência de outro caminho. Ao fechar, o ator libera o sinal e a referência e ignora respostas tardias. | Fechar não conclui a tentativa em Drafts. Se ainda estiver lá, reaparece ao reabrir. Se já foi consumida, a nova abertura compara a base da cópia recriada com a leitura antes de enviar. Quem confirma o descarte em `discardAndClose(_:)` sempre sai, mesmo com o disco falhando ou divergência de identidade. Antes de apagar, o Editor relê o disco e remove só a cópia desta edição, inclusive a que chegou ao disco sem confirmação. Uma cópia que a pessoa ainda não viu fica para a próxima abertura. O registro e a tentativa que não puderam ser atualizados ou removidos ficam como estavam e reaparecem ao reabrir. `draftError` continua disponível depois de fechar para a tela avisar. |

Após a conciliação, se o texto em edição coincide com a leitura da Máquina e não há cópias em disputa nem pendências, a base passa a ser a versão lida. Isso vale ao abandonar a verificação e quando um terceiro deixou o mesmo texto. O próximo rascunho e o próximo Salvar usam a base, o tipo de quebra de linha e a presença ou ausência da quebra final dessa mesma leitura. Uma edição divergente conserva seu texto e seu formato. Quando o texto difere e a Máquina mudou em relação à base, o conflito continua impedindo o envio sem decisão.

Se há uma edição posterior no diário, a gravação de 1 s verifica a cópia em disco e grava no mesmo turno do ator de Drafts. Quando só a base da edição anterior mudou, a nova revisão e as teclas que chegarem durante a gravação herdam essa base. Assim, se `finishSave` ocorrer antes, a gravação conserva a base publicada. Se ocorrer depois, Drafts atualiza a nova revisão. Uma recusa mantém a base anterior. A conferência de geração continua a cargo de `store`.

Depois de uma publicação confirmada, a releitura local já adota a base, antes de comparar com a Máquina. A comparação com o hash enviado decide sozinha quando a tentativa terminou em recusa e a Máquina tem exatamente os bytes enviados. A edição posterior continua esses bytes e adota a versão lida, sem pergunta de conflito. Repetir a conferência após quedas não equivale a abandoná-la. `sentBytesOnMachineSettleRefusal` e `repeatedDropsKeepAttempt` cobrem os dois casos.

A recriação usa uma distinção de `DraftStore.finishSave`. A recusa deixa a edição no disco, a publicação consome o único registro da revisão enviada e o abandono é sinalizado separadamente. Para proteger a cópia recriada, o Editor usa o hash da tentativa marcada e a contagem dos bytes formatados da mesma revisão e base. Se a chave ocultou a tentativa ao receber `unknown`, o Editor calcula tamanho e hash a partir da edição imutável enviada nesta visita, desde que ainda corresponda à origem consumida. Não se usa o tamanho da edição posterior. Os segundos ficam desconhecidos até a leitura. A ausência no inventário não libera Salvar. Se a Máquina voltou ao conteúdo original, a divergência com a base de publicação exige conflito. Uma referência que não permite comprovar a revisão exige nova conferência.

Do início ao retorno da confirmação de uma cópia guardada, `confirmingStoredCopy` indica somente leitura. A composição bloqueia a entrada e `replace` recusa a tecla sem enfileirá-la. Confirmar a memória mantém a edição disponível. A falha libera a entrada e mantém o texto para nova escolha.

A faixa da conferência usa “Verificando o salvamento…” enquanto ela dura. Após erro, mostra “Ainda não foi possível confirmar”, a causa, “Verificar de novo” e “Continuar editando”. Sem tentativa em `pending`, repetir somente `retryDraft()`. Depois de digitar, mostrar “Último salvamento não confirmado · Verificar” com o motivo “Verifique o último salvamento antes”. Na conferência com o editor aberto, arquivo ausente, permissão negada, UTF-8 inválido e excesso de tamanho mantêm o bloqueio e a possibilidade de copiar o texto. Só afirmar que o texto está guardado se `durable` for verdadeiro. A pergunta de sair segue `loss.editorText`, conforme [Fechar](#fechar).

### Perguntas e respostas

Uma `Question` guarda o que a pergunta mostrou: o texto em edição, as cópias, a versão lida da Máquina, os envios não confirmados e o que se perde (`loss`, `keepsCopies`). A tela pega esse valor do estado que está exibindo e o devolve na resposta. Nunca pedir uma pergunta nova para responder a um aviso antigo.

A pergunta vale só para o editor e a abertura que a fizeram. Outro editor com o mesmo texto, ou o mesmo arquivo reaberto, responde `changed` e não muda o próprio estado (`questionBelongsToTheEditorThatAsked`, `questionBelongsToTheOpeningThatAsked`, `choiceBelongsToTheEditorThatAsked`).

O Editor refaz a pergunta no instante do efeito, sem espera entre conferir e bloquear a entrada ou começar o efeito. Se ela não for a mesma, responde `changed`: nada é apagado, gravado por essa resposta ou enviado. Uma resposta vale uma vez. Dispensar a pergunta com `dismiss()` também a encerra.

Regras para a tela:

- **Uma resposta por pergunta.** O segundo toque na mesma confirmação volta `changed` sem nada ter mudado. A tela responde uma vez por pergunta e não avisa na repetida.
- **Sair que não saiu.** Se Sair ou Salvar e fechar volta `changed`, com `closed` falso e `prompt` `nil`, chamar `requestClose()` de novo. Sem isso, o toque parece não fazer nada.
- **O que dizer depois de `changed`.** Usar os textos de [Quando algo mudou](#quando-algo-mudou).

| `Answer` | Significado |
|---|---|
| `accepted` | A resposta foi aceita. O estado diz o resultado. |
| `changed` | O que a pergunta mostrou mudou, ou ela já foi respondida. |
| `unavailable` | A pergunta vale, mas esta ação não. O motivo está no estado, como em `conflictActions`. |

| Pergunta | O que ela mostra | O que cada resposta faz | O que a invalida |
|---|---|---|---|
| Sair, `prompt == .leave`, de `state.question` | O texto em edição e se ele se perde (`loss.editorText`). Se ficam cópias (`keepsCopies`). | `discardAndClose(_:)` fecha e só perde o texto se `loss.editorText`. Sem `keepsCopies` nem envio em curso ou sem confirmação, tenta apagar a cópia deste texto. Se o aparelho não deixa, fecha do mesmo jeito. O que ficou está em `remainder`. `saveAndClose(_:)` envia e fecha depois, conforme [Salvar e fechar](#salvar-e-fechar). `dismiss()` volta à edição. | Texto, cópias, versão da Máquina, envio, resposta anterior ou `dismiss()`. Digitar também fecha a pergunta. |
| Descartar o recuperado, `prompt == .discardRecovered`, de `state.question` | O texto recuperado, que se perde. A versão da Máquina que volta à tela. | `confirmDiscardRecovered(_:)` apaga a cópia e mostra a Máquina. `dismiss()` volta à edição. | O mesmo. Digitar também fecha a pergunta. |
| Conflito, `prompt == .conflict`, de `state.question` | O texto em edição, que Recarregar perde. Que a Máquina mudou. | `reload(_:)` relê a Máquina, apaga a cópia e mostra a leitura. Se a leitura falha, o texto fica. `resolveConflict(_:)` entrega o texto a Salvar com a decisão de sobrescrever. `dismiss()` volta à edição. | O mesmo. Digitar mantém o conflito aberto, com uma pergunta nova. |
| Usar uma cópia, `state.question(choosing: .stored(ref))` | Quantas outras cópias se perdem (`loss.copies`) e se o texto em edição se perde (`loss.editorText`). | `choose(_:)` põe a cópia na tela e apaga as outras. Cancelar não chama nada. | Texto, cópias, versão da Máquina, envio ou resposta anterior. |
| Usar o texto em edição, `state.question(choosing: .memory)` | Quantas cópias se perdem. | `choose(_:)` grava o texto e apaga as cópias. Cancelar não chama nada. | O mesmo. |
| Apagar as sobras de uma escolha guardada, `state.question(choosing: .memory)` com `choiceOutcome == .stored` | Quantas sobras se perdem. | `choose(_:)` apaga as sobras. Cancelar não chama nada. | O mesmo. |
| Abandonar a verificação, `state.abandonQuestion` | Que há um envio sem confirmação. Nenhum texto se perde. | `abandonVerification(_:)` deixa de comparar com o envio e relê a Máquina. Cancelar não chama nada. | O mesmo. |

Se a pergunta disse que o texto fica guardado e a gravação falha na hora de sair, a resposta também é `changed`. O editor continua aberto e a pergunta volta dizendo que o texto se perde.

Duas mudanças não invalidam, porque a resposta passa a perder menos do que a pergunta disse: o texto que ainda não estava guardado passou a estar, e sair passou a conservar cópias. O contrário invalida.

Recarregar, descartar, sair e usar uma cópia bloqueiam a entrada desde o aceite. Uma tecla aceita antes disso, inclusive enquanto a resposta espera uma etapa local da conferência, muda o texto e leva a `changed`. Usar o texto em edição não bloqueia a entrada. Se uma tecla chega antes da gravação, a resposta é `changed`. Se chega durante a gravação, continua o texto escolhido.

Sobrescrever e Salvar e fechar também não bloqueiam a entrada. Uma tecla que chega depois do aceite, antes de o envio sair, vai no envio. É o texto mais novo da pessoa, e Salvar ainda pede a própria confirmação antes de sobrescrever.

A pergunta de conflito não mostra o conteúdo da Máquina. Sobrescrever vale para o que estiver lá quando Salvar pedir a própria confirmação.

`answerToAnOldQuestion` confere cada linha com cada coluna: texto novo, texto refeito igual, cópias, versão da Máquina, envio, repetição e `dismiss()`. `answerToTheOpenQuestion` confere o efeito de cada resposta. `answerToLeaveDoesNotCoverLaterText`, `confirmationDoesNotCoverLaterText` e `keystrokeDuringTheWaitKeepsItsText` cobrem a perda de texto digitado depois que a pergunta abriu, inclusive durante a espera da resposta.

### Posse da cópia

O Editor só apaga ou substitui uma cópia que esta edição gravou ou que a pessoa viu. `Possession` é a única autorização, e `persist` e `forget` não funcionam sem ela. Ela só nasce de três formas:

- **Reconhecida.** A releitura não encontrou cópia, ou encontrou o registro que esta edição escreveu, com o texto, o formato e a revisão que ela entregou a Drafts. Só a base pode mudar, porque a conclusão de Salvar a atualiza. `DraftOpen.origin` informa o registro antes da primeira gravação, então uma gravação que chegou ao disco sem confirmação também é reconhecida.
- **Mostrada.** O texto da cópia passou a ser o texto do editor no mesmo turno, por `show`.
- **Escolhida.** `reconcile` recebeu exatamente as referências exibidas e confirmadas.

Qualquer outra cópia encontrada numa releitura vai para `copies`, sem alterar o disco, e o Editor fica sem autorização até a escolha. Em Drafts, `discard` exige a origem e a revisão da cópia, além da abertura. Se a segunda de duas gravações seguidas falhar e a primeira tiver chegado sem confirmação, o conteúdo não coincide com a última entregue. O Editor então conserva a cópia e pergunta.

Se a exclusão falhar, o Editor relê o disco. `durable` só continua verdadeiro se a releitura confirmar a cópia. Se ela saiu e só a confirmação falhou, a próxima gravação ou a saída sem escolha guarda o texto de novo.

Concluir um envio apaga a cópia que ele publicou, e só Drafts sabe disso. Enquanto há um envio em curso, sem resposta ou recusado, a lembrança do Editor não prova que a cópia existe. Antes de gravar, o Editor confere a cópia e, quando necessário, consulta `DraftStore.holds` para saber se o registro ainda existe. O que a conferência encontra decide:

| No aparelho | O Editor | Teste |
|---|---|---|
| A cópia foi lida e corresponde à edição | Continua contando com ela. | `copyCountsAgainAfterALockedCheck` |
| A leitura do conteúdo da cópia falhou, inclusive por falta da chave | Avisa que não foi possível conferir as cópias e que o texto em edição pode se perder. | `missingContentKeyWarnsBeforeLeavingAndPreservesCopy`, `unreadableCopyBeingSentIsNotPromised` |
| Cópia ilegível vista só no inventário, com envio em curso | Avisa que o texto em edição se perde. | `inventoryDoesNotPromiseUnreadableCopyDuringSend` |
| Cópia ilegível vista só no inventário, sem envio em curso | Avisa que o texto em edição se perde e que as cópias continuam no aparelho. Sair preserva o registro. | `inventoryOnlyUnreadableCopyStaysWhenLeavingWithoutSend` |
| A cópia saiu | Grava de novo o texto que ainda precisa dela, com a versão enviada como base. | `leavingDuringASendKeepsRetypedText`, `unconfirmedSettlementStoresTheTextAgain`, `mismatchAfterASendKeepsTheText` |
| Só a cópia que o envio publica, com o mesmo texto redigitado depois de ele sair | Não conta com ela: o envio a apaga ao concluir. Grava outra. Enquanto não consegue, sair avisa que o texto se perde. Numa disputa vale o mesmo para a cópia com envio não confirmado. | `leavingDoesNotCountTheCopyTheSendWillTake`, `leavingDoesNotCountTheCopyOfAnEarlierSend`, `disputeDoesNotCountTheCopyTheCheckWillTake` |
| Não dá para ler, com o aparelho bloqueado ou o disco falhando | Deixa de contar com ela até conseguir ler. `durable` e `keepsCopies` ficam falsos, `draftError` diz a causa e sair avisa que o texto se perde. | `leavingDuringASendSaysWhatItCannotSee`, `copyLeftUnseenIsCountedAgain`, `copyCountsAgainAfterALockedCheck`, `consumedCopyFoundAfterALockGivesItsBase`, `unansweredWriteMayHaveReplacedTheCopy` |

Fechar faz essa conferência antes de perguntar, e de novo ao responder. Se nesse intervalo a cópia saiu e não pôde ser regravada, ou não pôde ser vista, a resposta é `changed` (`deviceLockedAfterTheQuestionAsksAgain`). O mesmo vale numa disputa: a conferência de um envio antigo pode apagar uma cópia exibida, e o texto igual a ela deixa de contar como guardado (`disputedCopyTakenByACheckIsNotCounted`).

Com um envio em aberto, `durable`, `pending` e `leavingKeepsCopies` descrevem a última conferência. Se Salvar concluir por fora a tentativa **deste caminho**, a referência só sai em `retryDraft()`, que compara com a Máquina. Por isso a composição chama `retryDraft()` logo depois da conclusão. Digitar ou perder atividade não libera Salvar (`ownSendStillWaitsForTheComparison`).

A tentativa de **outro caminho** só prende Salvar enquanto existe. Um editor que fechou com o envio em curso avisa, quando a resposta chega, quem abriu o mesmo arquivo depois. Esse editor confere o aparelho, e Salvar volta sem `retryDraft()`, mesmo com cópia própria (`saveReturnsWhenTheOtherSendEnds`). O aviso também vale para um envio que a chave ou o disco escondeu: o arquivo pode ter mudado, e o texto desfeito continua precisando de cópia até a próxima leitura (`undoneTextWaitsForASendItCouldNotSee`).

Antes da resposta, o registro do processo sabe que outra abertura deste arquivo tem um envio a caminho, mesmo que a chave o esconda. Até ele terminar, o texto desfeito precisa de cópia, e nenhuma leitura o troca (`undoneTextOutlivesAHiddenSendStillOnItsWay`), nem quando a diferença é só a quebra de linha no fim (`finalLineBreakWaitsForAnotherSend`). O mesmo vale quando a quebra final veio do arquivo aberto e a leitura já não a traz: enquanto houver envio sem resposta, a conferência não muda nenhum byte do rascunho. O formato lido só é adotado depois que o envio termina, pela regra da conciliação (`readFormatWaitsForAnotherSend`). Se o envio termina durante uma leitura pedida antes, a resposta dela não desfaz esse aviso (`newsOfASendOutlivesAnOlderReading`, `newsFromTheDeviceOutlivesAnOlderReading`). Vale também para quem ainda não digitou, na primeira leitura, na conferência ou em Recarregar: esse editor segue a Máquina, mas o que for digitado e desfeito depois precisa de cópia até a próxima leitura (`newsBeforeTheFirstWordOutlivesAnOlderReading`). Se o aviso chega durante um envio deste editor, nem o texto enviado está provado na Máquina, e uma cópia dele fica (`newsDuringItsOwnSendOutlivesTheAnswer`). Se outra parte concluir a tentativa, o Editor percebe na gravação seguinte (`nextWriteNoticesTheOtherSend`).

Quando uma tentativa some do inventário, por este caminho ou por outro, o arquivo pode ter mudado depois da última leitura. O texto igual a essa leitura deixa de estar provado na Máquina e continua precisando de cópia até a próxima leitura. O mesmo vale quando o envio conclui, mas a resposta chega depois de a sessão deixar de ser desta Máquina. Testes: `mismatchAfterASendKeepsUndoneText`, `undoneTextOutlivesTheSendOfAnotherPath`, `undoneTextWaitsForAHiddenSend`, `settledSendOfAnotherPathLeavesNoPromise`.

Se o envio terminou sem resposta, o texto desfeito conta como edição posterior e vai para o diário, mesmo que a leitura do inventário falhe nesse instante.

| Chamada | O que prova que a cópia é desta edição ou foi vista | Teste |
|---|---|---|
| Editor `persist` → `store` | `Possession`. A abertura ainda precisa apontar para o mesmo registro e a revisão precisa superar a guardada. | `typingKeepsUnseenCopy`, `staleOpening` |
| Editor `forget` → `discard` | `Possession` com origem e revisão. Drafts recusa outra origem, outra revisão ou tentativa pendente. | `reloadOffersUnseenCopy`, `leavingKeepsUnseenCopy`, `staleWritersAndDiscard` |
| Editor `start` → `forget` | O texto guardado é igual à leitura da Máquina que acabou de chegar e está na tela, e nenhum envio de outra abertura está a caminho ou terminou durante a leitura. | `equalAndUndo`, `copyOutlivesAFirstReadingOlderThanTheSend` |
| Editor `retryDraft` → `persist` → `forget` | O texto guardado é igual à leitura remota feita nesta conferência. Antes dela, ou se ela cair, a cópia fica. Se a leitura nova difere, o texto continua na tela como recuperado e a pergunta de conflito abre. | `oldReadingDoesNotEraseDraft` |
| Editor `saved` → `persist` → `forget` | Salvar acabou de confirmar que a Máquina tem o texto. | `noGhostAfterVerifiedSave` |
| Editor `replace`, relógio e saída → `persist` → `forget` | A pessoa voltou ao texto da Máquina, e a cópia guarda outro texto, que esta edição substituiu. Uma cópia igual ao texto na tela não sai por esse caminho. | `equalAndUndo`, `oldReadingDoesNotEraseDraft` |
| Editor `confirm` → `reconcile` | Referências exatas exibidas e confirmadas. | `deferAndRevalidate`, `choiceAfterReloadDecidesUnseenCopy` |
| Editor `loadDraft` → `reconcile` automático | Textos idênticos byte a byte e sem tentativa. Um exemplar fica, ainda sem posse. | `identicalCopies` |
| Editor `submit` → Salvar → `beginSave`, `markPublishing` | A geração de `Possession`. Salvar exige `copies` vazio e nenhum erro local. Regravam o mesmo texto com a tentativa. | `newBlockBeforeSave`, `staleOpening` |
| Drafts `finishSave` | Tentativa e prova da publicação. Só apaga a revisão enviada e publicada. Uma revisão posterior fica com a nova base. | `proofAndNewerEdit`, `noGhostAfterVerifiedSave` |
| Drafts `finishNotSent`, `finishPrevious`, `clearShadows` | Tentativa exata. Só tiram a tentativa ou mudam a base, e o texto fica. O registro só sai se já não tinha texto. | `previousChoiceCoversAllShadows`, `publishedShadowKeepsItsOwnBase` |
| Drafts `retireHiddenShadows` | Cria um comprovante novo e não altera cópia. | `tamperedReceiptIsIsolated` |
| Drafts `discardSaved` | Referência exibida, com impressão digital dos bytes, conferida de novo após a confirmação. | `registrationReturnsDuringDiscard` |
| Drafts `discardUnreadable` | Inventário ilegível exibido, igual antes e depois da confirmação. | `temporaryLossAndExactConsent`, `changedWhileAsking` |
| Drafts `removeAll` | Remoção da Máquina. É interna, sem chamada no Editor. A confirmação pertence a Máquinas. | `selectiveRemoval` |

`everyShortSequenceKeepsUnseenText` percorre todas as sequências de três passos com a chave e de quatro sem ela, e as de três com o rascunho oculto igual à leitura da abertura, entre digitar, mudar a Máquina, perder e recuperar a chave, recarregar, descartar e sair, falhar o disco e reabrir. `longSequencesKeepUnseenText` acrescenta sequências sorteadas com semente fixa, a partir de uma abertura sem a chave e de um conflito com o rascunho ainda oculto, exclusão recusada, gravação e exclusão sem confirmação, desfazer, prazo de 1 s, conferência, saída sem escolha e as duas escolhas. A cada passo, nenhum texto pode sumir do disco sem ter estado no editor nesta visita e sido substituído ou descartado pela pessoa, ou sem ter sido exibido e resolvido pela escolha, que conserva a cópia escolhida. A única outra saída é o texto ser igual ao que a Máquina tem naquele momento. No fim, tudo o que ficou precisa aparecer ao reabrir. Esses testes não enviam à Máquina. Os envios continuam em `shortPublicationSequences`.

### Conciliação, saída e cópias

Cada regra e o teste que a confere.

| Regra | Teste |
|---|---|
| Recarregar durante uma conferência não corre contra ela, e o texto digitado fica | `reloadCannotRaceVerification` |
| A escolha, com uma ou mais cópias, mantém a base certa: a do texto escolhido ou, na continuação, a que mudou desde então | `independentChoiceWithOneCopy`, `independentOverSinglePublication`, `choosingUnrelatedCopyKeepsConflict`, `continueAfterBaseChanges` |
| Texto igual ao da Máquina sem tentativa adota o formato dela. Mudança só de segundos atualiza a base, e de tamanho ou hash abre conflito | `equalWithoutAttemptAdoptsFormat`, `notSentKeepsBase`, `sizeOrHashConflict` |
| Descarte que falha mantém a verificação. Em disputa, a memória conserva o formato. Após resultado incerto, o diário herda a base que mudou | `failedDiscardKeepsVerification`, `disputedMemoryKeepsFormat`, `unknownJournalFollowsRebasedParent` |
| Sair funciona com gravação ou exclusão falhando, identidade divergente ou escolha pendente, recusa teclas durante a saída e conserva a tentativa | `leaveAfterFailedCleanFlush`, `leaveDisputedMemory`, `disputedExitPreservesAttempt`, `confirmedDiscardLeavesWithFailingDisk`, `confirmedDiscardLeavesUnremovableCopy`, `confirmedDiscardLeavesAfterMismatch`, `leavingRefusesInput` |
| Arquivo ausente oferece só copiar o rascunho | `missingFileOffersCopyOnly` |
| O próprio envio pendente na Máquina não abre conflito, só oferece verificar. Recarregar encerra a verificação | `pendingOwnUploadOnlyOffersVerification`, `reloadEndsVerification` |
| Abandonar a verificação depois de um sucesso não cria rascunho | `savedAbandonDoesNotCreateDraft` |
| Publicada a última linha vazia, o texto fica limpo | `publishedTerminalLineIsClean` |
| Depois de uma queda, um descarte que falha mantém a verificação e o texto | `failedDiscardKeepsVerification` |
| O abandono sobrevive à leitura que cai e deixa de comparar com o hash enviado | `abandonSurvivesFailedRead`, `abandonmentDropsRetainedHash` |
| Sustenta a faixa de conferência e a saída: reabrir com tentativa impede envio, o diário grava durante a leitura e a divergência de identidade num sucesso não vira Salvo. A tela ainda não existe | `reopenedRetryGate`, `journalDuringRead`, `mismatchOnSuccessfulResponse` |
| A remoção da Máquina apaga o que é dela e conserva, contando à parte, o que não consegue atribuir | `oldUnreadableRemainder`, `selectiveRemoval` |
| O texto posterior se distingue do enviado pelos bytes enviados | `recoveryComparesSentBytes` |
| Repetir a transferência conserva a origem. A conclusão anterior cobre todas as sombras. Cadastro que volta durante o descarte, comprovante adulterado e pasta por link não apagam nem alteram o que não devem | `repeatedTransferKeepsOrigin`, `previousChoiceCoversAllShadows`, `registrationReturnsDuringDiscard`, `tamperedReceiptIsIsolated`, `rejectLinkedFolder` |
| A cópia anterior legível conserva a própria base | `publishedShadowKeepsItsOwnBase` |
| Um comprovante adulterado fica isolado e pode ser descartado | `tamperedReceiptIsIsolated` |
| A gravação enfileirada e o diário mantêm a base publicada | `queuedAutosaveKeepsPublishedBase`, `journalKeepsSettledBase` |
| A ordem das cópias na lista é estável | `stableChoiceOrder` |
| Repetir a escolha do texto depois de uma exclusão que falhou não duplica nem perde nada | `retryMemoryAfterFailedUnlink` |
| Depois de reiniciar, a edição de origem independente fica em disputa com a cópia guardada, sem sobrescrevê-la | `unknownThenTwoCopies`, `restoreWhileEditing` |
| Verificar antes de a chave voltar mantém o bloqueio e a base correta | `verificationBeforeKeyRetry`, `unknownJournalFollowsRebasedParent` |
| O texto digitado durante a carga local de `retryRead` é guardado, mesmo com o prazo de gravação já consumido | `inactiveDuringRetryRead`, `typingDuringRetryRead` |
| A confirmação de cópia guardada recusa digitação. A do texto em edição a conserva | `storedChoiceRejectsConcurrentInput`, `storedChoiceStaysReadOnlyThroughInventory`, `memoryChoiceKeepsConcurrentInput` |
| Interrompida entre a etapa local e a remota, a verificação conserva a base, inclusive sem a chave | `recreatedBaseAcrossRestart`, `verificationBeforeKeyRetry` |
| Sequências de publicação mantêm os formatos e os conflitos reais | `shortPublicationSequences`, `reconciledFormat`, `divergentFormatStaysLocal` |
| Recarregar funciona sem cópia guardada ou com gravação sem confirmação, e quando é recusado diz por quê | `reloadWithoutStoredCopy`, `reloadRemovesUnconfirmedWrite`, `refusedReloadSaysWhy` |
| O texto desfeito durante um envio sem resposta fica guardado | `undoDuringUncertainSaveIsKept`, `undoSurvivesUnreadInventory`, `undoSurvivesFailedConclusion`, `reopenedUndoWaitsForComparison` |
| Desfazer sem a chave e digitar depois que ela volta continua gravando | `undoWithoutKeyKeepsRevision` |
| Depois de uma recusa, um terceiro conteúdo do mesmo tamanho abre conflito | `refusalWithSameLengthThirdParty` |
| Uma cópia nunca mostrada não é apagada nem substituída quando a chave volta | `reloadOffersUnseenCopy`, `typingKeepsUnseenCopy`, `leavingKeepsUnseenCopy`, `choiceAfterReloadDecidesUnseenCopy`, `everyShortSequenceKeepsUnseenText`, `longSequencesKeepUnseenText` |
| Descartar o recuperado ou escolher uma cópia limpa `reloadError` | `discardClearsReloadError`, `choiceClearsReloadError` |
| Um rascunho igual a uma leitura antiga da Máquina não é apagado | `oldReadingDoesNotEraseDraft`, `oldReadingAfterRefusedCleanup`, `everyShortSequenceKeepsUnseenText` |
| Depois de uma exclusão sem confirmação, `durable` só vale se a cópia ainda estiver no disco | `unconfirmedDeletionIsNotDurable` |
| Descartar e sair remove a gravação sem confirmação e não acusa erro quando nada havia | `leavingRemovesUnconfirmedWrite`, `leavingWithNothingStoredHasNoError` |
| Sair durante uma disputa não remove registro | `leavingDisputeKeepsEveryRecord` |


#### Estados para a tela e integração com Salvar

- Com tentativa marcada antes da primeira conferência, mostrar “Último salvamento não confirmado · Verificar”. Se `identityMismatch` for verdadeiro, omitir Verificar, permitir copiar e exigir nova visita. Salvar informa o resultado da tentativa verificada. Uma leitura boa, sozinha, não prova publicação. `needsDraftRetry` sem tentativa pede somente `retryDraft()`. Se a chave ocultou a referência, o Editor guarda a evidência do envio na visita. A confirmação de outra origem ou o abandono a invalida.
- Durante `refreshing`, mostrar “Verificando o salvamento…” quando a operação for uma conferência. Usar `endVisit()` para saída involuntária durante a leitura remota e não iniciar outra leitura. `abandonedVerification` indica que a pessoa já abandonou. Se a leitura cair, oferecer repetir a comparação sem perguntar de novo pelo abandono. Guardar a última causa apresentada mesmo que a digitação limpe o erro. Após descartar o recuperado com `readError`, avisar que o texto é da leitura anterior e repetir `retryDraft()`.
- `readError == .missing` na abertura oferece `copyOnly` para examinar e copiar, sem ativar edição ou envio. `retryRead()` volta a tentar a abertura. Com um editor já aberto, copiar de `text`. Uma falha de acesso ao rascunho continua em `draftError`.
- Se a memória em disputa não está durável, mostrar “O texto em edição ainda não pode ser guardado” e “Copie-o ou continue com uma das cópias guardadas. Se o app fechar, este texto se perde.” Ações “Copiar todo o texto”, “Escolher uma cópia” e “Continuar editando”. `canChoose` informa se é possível confirmar uma cópia ou o texto atual. Com duas publicações distintas, verificar antes de escolher. `prompt == .leave` pede confirmação para descartar o texto só em memória. `dismiss()` conserva a edição.
- Antes de ligar o app, a composição de Proteção deve entregar um único `DraftStore` por instalação no processo, inclusive em duas janelas concorrentes. Registro ilegível ou ausente com arquivos exige saída confirmada que preserve a pasta original, sem reutilizar gerações. São os itens 3 e 4 de Proteção 3. Este pacote recebe o ator por injeção e não cria o registro.

### Conflito, escolha e saída

Desenho: seção 15.1. O módulo informa o que a tela precisa saber. Não há tela aqui.

#### Ações diante do conflito

`state.conflictActions` existe exatamente enquanto `prompt == .conflict`. `reload` e `overwrite` são `nil` quando a ação vale e trazem o motivo quando não vale. Recarregar e o descarte do recuperado têm uma regra. Salvar, Salvar e fechar e Sobrescrever têm outra. A oferta e a ação consultam a mesma, então um botão ativo nunca é ignorado em silêncio. Se a chave some entre a oferta e o toque, Sobrescrever e Salvar e fechar respondem `accepted`, não enviam nada e a mesma pergunta reabre (`anActionThatCouldNotSendAsksAgain`). Em Sobrescrever, `conflictActions` traz o motivo. Em Salvar e fechar, a tela segue [Salvar e fechar que não enviou](#salvar-e-fechar-que-não-enviou). Num Salvar comum, `canSave` fica falso e o motivo está em `unreadable`, `pending` ou `draftError`. Se a pessoa desfaz a edição enquanto o conflito chega, não há o que enviar e a pergunta não abre. O motivo fica em `saveError == .conflict`, e a pergunta volta no próximo Salvar com edição.

| Motivo | O que dizer |
|---|---|
| `checking` | “Verificando…” |
| `unconfirmedSave` | O último salvamento deste arquivo não foi confirmado. Oferecer Verificar salvamento. |
| `unconfirmedSaveElsewhere(caminho)` | “Há um salvamento não confirmado deste arquivo em {caminho}” |
| `copies` | Primeiro escolher entre as cópias, ou conferir de novo uma escolha que não terminou. |
| `unreadableCopies` | Há uma cópia deste arquivo que não pode ser lida agora. Textos em [Cópia ilegível](#cópia-ilegível). Recarregar só fica preso pela cópia deste mesmo caminho, porque teria de removê-la. Sobrescrever também fica pela de outro caminho. |
| `draft(erro)` | Sobrescrever precisa guardar uma cópia do texto antes, e não conseguiu. |

As outras ações têm a mesma regra:

| Oferta | Ação |
|---|---|
| `canEdit` | `replace` |
| `canPreview` | `togglePreview()` |
| `canSave` | `save()`. Com a pergunta de conflito já aberta, ela continua |
| `canSaveAndClose`, com `prompt == .leave` | `saveAndClose(_:)` |
| `canVerify` | `retryDraft()` |
| `canReadAgain` | `retryRead()` |
| `canCancelReading` | `cancelReading()`, para Recarregar e para a conferência |
| `canDiscardRecovered` | `requestDiscardRecovered()` e `confirmDiscardRecovered(_:)` |
| `canChoose`, com `question(choosing:)` | `choose(_:)` |
| `abandonQuestion` | `abandonVerification(_:)` |
| `canDefer` e `canResume` | `deferChoice()` e `resumeChoice()` |

Uma conferência lenta não prende a escolha. Usar esta e Decidir depois interrompem a leitura da Máquina. O salvamento não confirmado continua por verificar.

Para **Abrir** o outro caminho de `unconfirmedSaveElsewhere`, chamar `requestClose()`, esperar `closed` e só então `begin`. Os dois caminhos são do mesmo arquivo, e abrir antes devolve a cena atual.

#### Cópia ilegível

Com a chave de índice disponível e a chave do conteúdo perdida, Drafts ainda vincula a cópia ao arquivo no inventário. A cópia bloqueia Salvar e **Tentar de novo** repete a leitura sem desbloquear Salvar enquanto a chave continuar perdida e a cópia estiver no aparelho (`lossAndRecovery`).

A integração da tela do Editor deve oferecer:

- Fora do conflito, com `canDiscardUnreadable` verdadeiro, mostrar no editor “Há uma cópia não salva deste arquivo que não pode ser lida. Tente de novo ou descarte essa cópia em Ajustes.” e o botão **Tentar de novo**, que chama `retryDraft()`.
- Manter **Copiar todo o texto** disponível sempre que `copiesUnchecked` for verdadeiro ou `unreadable` não estiver vazio, inclusive se a chave estiver indisponível por enquanto.
- Permitir acessar Ajustes preservando o texto aberto. Se o acesso exigir fechar o editor, orientar a pessoa a copiar todo o texto antes de fechar.

| Situação | Texto | Ações |
|---|---|---|
| Recarregar e Sobrescrever presos, `canDiscardUnreadable` verdadeiro | “{arquivo} mudou em {máquina}” / “Há uma cópia não salva deste arquivo que não pode ser lida. Antes de escolher a versão, tente de novo ou descarte essa cópia em Ajustes.” | **Tentar de novo**, que chama `retryDraft()` / **Continuar editando** |
| Os dois presos, `canDiscardUnreadable` falso | “{arquivo} mudou em {máquina}” / “Há uma cópia não salva deste arquivo que não pode ser lida agora. Ela continua neste aparelho.” | As mesmas |
| Só Recarregar vale | “Para sobrescrever, o Tailterm precisa ler uma cópia não salva deste arquivo, e não conseguiu.” | **Recarregar** / **Cancelar** |

#### Edição desfeita enquanto o conflito chegava

Com `saveError == .conflict`, `dirty` falso e nenhuma pergunta aberta: “{arquivo} mudou em {máquina}” / “Você não tem alterações a perder.” / **Ver versão atual**, que chama `retryDraft()` / **Continuar editando**.

#### Resultado da escolha

`state.choiceOutcome` fica depois de uma escolha que não terminou. É `nil` se ela terminou ou se nenhuma foi feita.

| Valor | O que está provado | Tela |
|---|---|---|
| `nothingStored` | Esta tentativa não gravou nem apagou nada. | Dizer “Nada foi apagado” só com `erasedEarlier` falso. Com ele verdadeiro, uma tentativa anterior pode ter apagado uma cópia: dizer “Nenhuma cópia foi apagada desta vez.” Com `choice == .changed`, o título segue `change(in:)`, em [Quando algo mudou](#quando-algo-mudou). Se `copies` estiver vazio, “Ver de novo” chama `retryDraft()`. |
| `stored(remaining: n)` | A escolha está guardada e restam `n` outras cópias. | Marcar `state.chosen` como “Escolhida” e oferecer Apagar…, com nova confirmação, só se `loss.copies` for maior que zero. Ver [Sobra que não pode ser lida](#sobra-que-não-pode-ser-lida). Se repetir falhar, inclusive sem conseguir ler o aparelho, este resultado continua. Uma sobra escondida pela falta da chave não aparece em `copies`, mas conta em `n` (`hiddenLeftoverStillCounts`). |
| `storedUnchecked` | A gravação da escolha foi confirmada. Só uma releitura bem-sucedida permite contar o texto e as cópias como guardados ao sair. | Não mostrar lista. Oferecer `retryDraft()`. |
| `unknown` | Nada. Parte das cópias pode ter sido apagada. | Não afirmar nada sobre as cópias. Oferecer Copiar todo o texto e `retryDraft()`. |

Apagar… usa as referências relidas depois da falha. Uma cópia nova no intervalo leva a `changed`, sem gravar nem apagar. A confirmação e os textos estão em [Apagar as sobras](#apagar-as-sobras). Se a pessoa digita depois da escolha, `chosen` e `choiceOutcome` somem e volta a pergunta normal. Salvar espera a escolha terminar.

O texto guardado pela escolha passa a ser a origem da edição mesmo quando a exclusão falha. Repetir a escolha conserva base, tentativa e vínculo com o envio, sem conflito contra o próprio salvamento. Texto independente e conteúdo de terceiro continuam a abrir o conflito depois da verificação.

#### Textos da confirmação

`loss` da pergunta, ou `state.loss(choosing:)`, devolve quantas cópias serão apagadas e se o texto em edição também se perde. O texto conta sempre que Fechar também o trataria como perdido, inclusive o desfeito depois de um envio sem resposta. A cópia já escolhida (`state.chosen`) ou continuada pelo texto em edição (`state.continued`) não conta quando a escolha é o texto. A escolha grava sobre ela. Marcar essa cópia na lista evita que o número pareça errado. Escolher uma cópia com o mesmo texto da tela não perde o texto. Cópias ilegíveis não contam nem são apagadas. Cancelar não chama `choose`.

| Escolha | Título | Aviso | Botão |
|---|---|---|---|
| Uma cópia, com uma outra | “Continuar com esta cópia?” | “A outra cópia será apagada deste aparelho. Isso não pode ser desfeito.” | **Usar esta e apagar a outra** |
| Uma cópia, com `n` outras | “Continuar com esta cópia?” | “As outras {n} cópias serão apagadas deste aparelho. Isso não pode ser desfeito.” | **Usar esta e apagar as outras {n}** |
| Uma cópia, e o texto em edição se perde | “Continuar com esta cópia?” | Acrescentar “O texto em edição também será descartado.” | O mesmo |
| A única cópia, e o texto em edição se perde | “Continuar com esta cópia?” | “O texto em edição será descartado. Isso não pode ser desfeito.” | **Usar esta e descartar o texto** |
| O texto em edição, com uma só cópia | “Continuar com o texto em edição?” | “A cópia guardada será apagada deste aparelho. Isso não pode ser desfeito.” | **Usar este texto e apagar a cópia** |
| O texto em edição, com `n` cópias | “Continuar com o texto em edição?” | “As {n} cópias guardadas serão apagadas deste aparelho. Isso não pode ser desfeito.” | **Usar este texto e apagar as {n}** |

Com `copies == 0` e `editorText == false`, a escolha não apaga nada e não há confirmação. O toque chama `choose(_:)` com a pergunta do estado exibido. Com qualquer perda, nenhuma escolha conclui sem confirmação.

#### Quando algo mudou

Depois de uma resposta `changed`, `question.change(in: state)` diz o que deixou de ser como a pergunta mostrou (`changedAnswerSaysWhatChanged`).

| `change(in:)` | Título | Texto | Ação |
|---|---|---|---|
| `text`, só o texto mudou | “O texto mudou enquanto você escolhia” | “Nada foi apagado. Confira a escolha com o texto atual.” | **Ver de novo** |
| `copies` | “As cópias mudaram enquanto você escolhia” | “Nada foi apagado.” | **Ver de novo** |
| `other`, inclusive quando a visita deixou de ser desta Máquina (`changedIdentityIsAChange`) ou a escolha foi adiada (`postponedChoiceIsAChange`) | “Algo mudou enquanto você escolhia” | “Nada foi apagado. Confira de novo.” | **Ver de novo** |
| `nil`, nada mudou | Não avisar. A pergunta já tinha sido respondida ou dispensada, ou o editor fechou. Escolha adiada nunca dá `nil`. | | |

Com `erasedEarlier`, ou ao apagar sobras, “Nada foi apagado.” vira “Nenhuma cópia foi apagada desta vez.” Os textos valem para a escolha entre cópias. Nas perguntas de sair e de conflito, seguir a regra de `requestClose()` e a pergunta nova que o estado trouxer.

Se a resposta de sair foi `changed` e `change(in:)` deu `text`, a pergunta que reabre começa com “O texto mudou depois que a pergunta abriu.” Ler `change(in:)` antes de chamar `requestClose()`.

#### Apagar as sobras

Em alerta, a partir de “Sua escolha foi guardada”. `{n}` é `loss.copies`.

| Sobras | Título | Texto | Botões |
|---|---|---|---|
| 1 | “Apagar a outra cópia?” | “A outra cópia será apagada deste aparelho. Isso não pode ser desfeito.” | **Cancelar** / **Apagar**, em vermelho |
| 2 ou mais | “Apagar as outras {n} cópias?” | “As outras {n} cópias serão apagadas deste aparelho. Isso não pode ser desfeito.” | **Cancelar** / **Apagar**, em vermelho |

Cancelar volta ao aviso. Se as cópias mudaram antes: “As cópias mudaram enquanto você escolhia” / “Nenhuma cópia foi apagada desta vez.” / **Ver de novo**. Se falhou de novo, o mesmo aviso com o número atual.

#### Sobra que não pode ser lida

`remaining` maior que `loss.copies` da pergunta `.memory` indica uma sobra que não pode ser lida agora. A chave dela pode sumir até com o alerta aberto (`hiddenLeftoverLeavesNothingToErase`).

- Com `loss.copies` zero, não oferecer Apagar. Mostrar “Sua escolha foi guardada” / “Outra cópia não pode ser lida agora. Ela continua neste aparelho.” / **Conferir de novo**, que chama `retryDraft()` / **Continuar editando**.
- Com `loss.copies` maior que zero, oferecer Apagar só para as que podem ser lidas e acrescentar ao aviso “Outra cópia não pode ser lida agora. Ela continua neste aparelho.”
- Só anunciar “Cópia apagada” se os dois números eram iguais na pergunta respondida e `choiceOutcome` ficou `nil` depois dela.
- Se a chave ainda faltar em Conferir de novo e só a escolhida estiver legível, `choiceOutcome` fica `nil` e Salvar volta. A sobra continua no aparelho e a pergunta reaparece quando a chave voltar. Isso não autoriza anunciar que ela foi apagada: se antes de conferir havia sobra ilegível e depois `copies` está vazio, mostrar “Outra cópia não pode ser lida agora. Ela continua neste aparelho.”

#### Salvar que falha sem parar

Se a chave de índice muda com o editor aberto, Salvar falha com `saveError == .failed`, sem outro sinal. A saída é **Tentar de novo**: `retryDraft()` e, se `canSave` continuar verdadeiro, `save()` (`saveWorksAgainAfterTheIndexChanges`).

“Não foi possível salvar {arquivo}” / “Seu texto está guardado neste aparelho.”, só com `durable` / **Tentar de novo** / **Continuar editando**.

#### Salvar e fechar

- Fecha quando a Máquina confirma o envio e não há nada mais novo para enviar. Texto digitado durante o envio vai em outro envio (`wordsTypedAtTheEndGoInAnotherSend`).
- Se a pessoa saiu do texto enviado e voltou a ele antes da resposta, a confirmação é mais antiga que esse texto. O Editor guarda uma cópia e fecha com `remainder == .stored`, e a tela mostra o aviso de [Depois de fechar](#depois-de-fechar). Se a Máquina ainda tiver esse texto, a cópia sai na próxima abertura. Se não tiver, Salvar abre a pergunta de conflito.
- Se essa cópia não puder ser guardada, o editor continua aberto e `prompt == .leave` diz que o texto se perde.
- Se o envio terminou e algo impediu fechar, o pedido de fechar acabou. Um Salvar posterior não fecha.
- `state.closingAfterSave` diz que um Salvar e fechar aceito ainda não terminou. Vale durante todos os envios do pedido e entre eles, inclusive quando já havia um Salvar em curso e `saveAndClose(_:)` voltou `accepted` na hora (`requestToCloseOutlivesTheFirstOfTwoSends`). Nem essa volta nem `status` provam que o pedido terminou.
- Depois de `saveAndClose(_:)` responder `accepted`, a tela espera `closingAfterSave` ficar falso. Se então `closed` for falso, `prompt` `nil` e `saveError` `nil`, ela chama `requestClose()` uma vez. O Editor fecha se nada se perde e pergunta se há texto novo (`closingOnceMoreAfterSaveAndClose`). Não vale para um Salvar comum, nem se a pessoa escolheu continuar no editor durante o envio, com `dismiss()`, que também encerra o pedido.
- Se a sessão deixa de ser desta Máquina no fim do envio, o pedido termina sem fechar (`requestToCloseEndsWithTheIdentity`).
- Com `closingAfterSave` verdadeiro, a tela não chama `requestClose()` por conta própria. Se a pessoa tocar em Fechar nesse intervalo, a pergunta abre, o pedido continua, e a tela retira a pergunta se `prompt` ficar `nil` ou `closed` ficar verdadeiro.
- Limite conhecido: se outro Salvar ou Salvar e fechar entrar no instante em que o envio anterior termina de gravar no aparelho, `closingAfterSave` pode ficar falso com o novo envio em curso. A chamada de `requestClose()` abre então a pergunta, e esse envio não fecha o editor. Nenhum texto se perde.

#### Salvar e fechar que não enviou

`saveAndClose(_:)` respondeu `accepted`, `closed` é falso, `prompt == .leave`, `dirty` é verdadeiro e `canSaveAndClose` é falso. O texto atual não foi enviado. A pergunta que reabriu não é a mesma de antes: a tela diz por que não salvou e não oferece Salvar e fechar (`refusedSaveAndCloseSaysWhy`).

Título: “{arquivo} não foi salvo”.

Com `identityMismatch`, usar os textos de [Fechar](#fechar). Com `copies` não vazio, o motivo é a escolha entre as cópias, já na tela. Nos outros casos, a primeira frase é o motivo. Usar a primeira linha que valer:

| Estado | Primeira frase |
|---|---|
| `pending` não vazio | “O último salvamento deste arquivo não foi confirmado.” |
| `unreadable` não vazio | “Há uma cópia não salva deste arquivo que não pode ser lida agora.” |
| `draftError` presente | “Não foi possível guardar uma cópia do seu texto antes de salvar.” |

A segunda frase diz o que se perde ao sair, como na tabela de [Fechar](#fechar):

| `question` | Segunda frase | Ações |
|---|---|---|
| `loss.editorText` falso | “Seu texto fica guardado neste aparelho.” | **Continuar editando** / **Sair** |
| `loss.editorText` verdadeiro e `keepsCopies` verdadeiro | “O texto em edição se perde. As cópias já guardadas continuam neste aparelho.” | **Continuar editando** / **Sair sem guardar**, em vermelho |
| `loss.editorText` verdadeiro, `keepsCopies` falso e `copiesUnchecked` verdadeiro | “Não foi possível conferir as cópias deste aparelho. O texto em edição pode se perder.” | As mesmas |
| `loss.editorText` verdadeiro, nos outros casos | “O texto em edição se perde.” | As mesmas |

Continuar editando chama `dismiss()`. Sair e Sair sem guardar chamam `discardAndClose(_:)` com a pergunta que está na tela.

#### Fechar

- `requestClose()` sempre responde sem esperar a rede. Ele interrompe a leitura da Máquina em Abrir, Tentar de novo, Verificar e Recarregar. Uma resposta tardia não altera nada, salvo a divergência de identidade, que bloqueia a visita. `state.reading` indica a espera pela Máquina.
- Uma troca local já iniciada por Recarregar termina antes. Se ela trocou o texto, não há mais o que perguntar.
- `cancelReading()` interrompe só a leitura, com o texto e a cópia intactos.
- Depois de um envio sem resposta, até o texto desfeito precisa estar guardado para sair sem pergunta, porque a Máquina pode já não ter esse texto.
- Um leitor que ignora o cancelamento não mantém o editor fechado, nem o texto, na memória.
- Com cópias em disputa e nada digitado, fecha sem pergunta. Com texto que só está na memória, pergunta. `leavingKeepsCopies` diz que sair não apaga nenhuma cópia e que ao menos uma continua no aparelho. A cópia que um envio em curso vai apagar ao concluir não conta (`keepsCopiesIsNotTheCopyBeingSent`). Uma falha na leitura do conteúdo aciona o aviso de que não foi possível conferir as cópias (`unreadableCopyBeingSentIsNotPromised`). Se o Editor só viu a cópia ilegível no inventário, com envio em curso a pergunta avisa que o texto em edição se perde (`inventoryDoesNotPromiseUnreadableCopyDuringSend`). Sem envio, avisa também que as cópias continuam no aparelho, pois sair preserva o registro (`inventoryOnlyUnreadableCopyStaysWhenLeavingWithoutSend`). Durante a preparação de um envio deste Editor, uma cópia ilegível vista só no inventário também fica fora da promessa (`inventoryOnlyUnreadableCopyIsNotPromisedDuringOwnSave`). A tela usa então “Sair sem guardar” em vez de “Descartar”. Vale para cópias em disputa, cópia ilegível e salvamento não confirmado.
- Escolher a linha por `question.loss.editorText`, e não por `durable`. O texto pode estar em uma cópia e `durable` ser falso. Se `loss.editorText` for falso, sair não perde o texto e a tela não pode dizer que perde. Para cada estado vale uma linha só (`everyQuestionToLeaveHasOneRow`, e as sequências do verificador em toda pergunta de sair que alcançam). “Em envio” quer dizer `status == .saving`, ou `pending` não vazio com `leavingKeepsCopies` falso. “Outra Máquina” quer dizer `identityMismatch` verdadeiro com `durable` falso:

| Estado | Texto | Ações |
|---|---|---|
| `loss.editorText` verdadeiro, outra Máquina | “Sair sem guardar este texto?” / “Não foi possível confirmar uma cópia deste texto. Ele pode se perder. Copie-o antes de sair.” | **Continuar editando** / **Sair sem guardar**, em vermelho |
| `loss.editorText` falso, em envio | “Ainda salvando {arquivo}” / “Se sair agora, será preciso verificar depois se ele foi salvo. Seu texto fica guardado.” | **Continuar aqui** / **Sair** |
| `loss.editorText` falso, fora de envio e `leavingKeepsCopies` falso. A pergunta ficou aberta e já não há o que perder | “Sair de {arquivo}?” / “Nada se perde ao sair.” | **Continuar editando** / **Sair** |
| `loss.editorText` falso, fora de envio e `leavingKeepsCopies` verdadeiro | “Sair de {arquivo}?” / “Seu texto fica guardado neste aparelho.” Com `pending` não vazio, `needsDraftRetry` ou `saveError == .unknown`, acrescentar “O último salvamento continua sem confirmação.” | **Continuar editando** / **Sair** |
| `loss.editorText` verdadeiro, sem ser outra Máquina, e `leavingKeepsCopies` verdadeiro | “Sair sem guardar este texto?” / “O texto em edição se perde. As cópias já guardadas continuam neste aparelho.” | **Continuar editando** / **Sair sem guardar**, em vermelho |
| `loss.editorText` verdadeiro, sem ser outra Máquina, `leavingKeepsCopies` falso e `copiesUnchecked` verdadeiro | “Sair sem guardar este texto?” / “Não foi possível conferir as cópias deste aparelho. O texto em edição pode se perder.” | **Continuar editando** / **Sair sem guardar**, em vermelho |
| `loss.editorText` verdadeiro, sem ser outra Máquina, `leavingKeepsCopies` falso e `copiesUnchecked` falso. Inclui o envio confirmado com texto novo e disco cheio | “Sair sem guardar este texto?” / “O texto em edição se perde.” | **Continuar editando** / **Sair sem guardar**, em vermelho |

- Com `identityMismatch` verdadeiro e `durable` falso, mostrar também no editor, junto do aviso de identidade: “Não foi possível confirmar que seu texto está guardado. Copie-o antes de fechar.” / **Copiar todo o texto**.
- `state.copiesUnchecked` indica que não foi possível conferir as cópias. O inventário ainda pode identificar um registro cujo conteúdo não pôde ser lido. Disco cheio não basta, porque ainda dá para ler (`uncheckedDeviceIsNotAnEmptyOne`).

- `state.remainder` diz, depois de `discardAndClose(_:)` ou de um Salvar e fechar que guardou uma cópia, o que ficou: `none`, `stored` ou `unknown`. O Editor relê o aparelho antes de responder, porque um envio pode ter publicado o texto e consumido a cópia. A tela usa os textos abaixo.

#### Depois de fechar

Aviso sem ação, conforme `state.remainder`:

| Como fechou | `remainder` | Aviso |
|---|---|---|
| Salvar e fechar | `stored` | “{arquivo} foi salvo” / “Uma cópia do seu texto ficou neste aparelho. Ela será conferida quando você abrir o arquivo de novo.” |
| Sair | `stored` | “Uma cópia de {arquivo} ficou neste aparelho.” |
| Sair | `unknown` | “Pode ter ficado uma cópia de {arquivo} neste aparelho.” |
| Qualquer um | `none` ou `nil` | Nada. Não dizer que nenhuma cópia ficou. |

`draftError == .stale` precisa oferecer Tentar de novo com `retryDraft()`, sem dizer que o texto está guardado. Recarregar não pede escolha entre dois textos idênticos.

#### Quando um rascunho pode ser apagado sem pergunta

Só em dois casos. A Máquina respondeu com o mesmo conteúdo a uma leitura pedida depois da última edição, sem envio de outra abertura a caminho nem terminado durante a leitura, ou a pessoa pôs outro texto no lugar. Isso vale também para a primeira leitura (`copyOutlivesAFirstReadingOlderThanTheSend`).

O Editor guarda qual texto trocou por último com Drafts: o que gravou, leu ou escolheu. Enquanto esse texto está na tela, ele não segue a Máquina, mesmo que a chave tenha sumido e a cópia não apareça. Por isso, se a cópia e a tela diferem, foi a pessoa que mudou o texto. Digitar e voltar ao mesmo texto não conta como mudança.

Uma leitura pedida antes de uma tecla não prova nada sobre o texto novo, mesmo igual: a Máquina pode ter mudado depois. O Editor guarda esse texto até uma leitura pedida depois dele.

| Digitar e voltar ao mesmo texto durante | A resposta traz | O Editor | Teste |
|---|---|---|---|
| Uma leitura | Outra versão | Conserva o texto na tela, guarda a cópia e abre a pergunta de conflito. | `undoneDuringAReadingIsNotReplaced` |
| Uma leitura | O mesmo conteúdo | Guarda a cópia até a próxima leitura. | `undoneDuringAnEqualReadingKeepsACopy` |
| Uma leitura | Nada: caiu, foi cancelada ou a visita terminou, com ou sem escolha | Guarda a cópia até a próxima leitura. | `undoneDuringAReadingThatBringsNothingKeepsACopy` |
| Um envio | A confirmação | Guarda a cópia até a próxima leitura. | `retypedDuringASaveKeepsACopy` |
| Um envio de Salvar e fechar | A confirmação | Guarda a cópia e fecha, ou não fecha se não conseguir guardar. | `retypedDuringSaveAndCloseKeepsACopy`, `retypedDuringSaveAndCloseAsksWhenItCannotBeKept`, `wordsTypedWhileTheSaveSettlesKeepACopy` |

Voltar ao texto da Máquina **antes** de uma leitura é desistir da edição. Não há cópia, e a leitura seguinte pode mostrar outra versão sem pergunta. “Ver versão atual” depende disso. A exceção é o envio de outra abertura deste arquivo, a caminho ou terminado depois que a última leitura foi pedida: aí o texto desfeito precisa de cópia até a próxima leitura, conforme [Posse da cópia](#posse-da-cópia).

#### Verificador independente

`Witness.swift` nos testes mantém a própria conta de cada texto da pessoa, por bytes. Um texto é devido desde que foi digitado ou encontrado no aparelho. Ele precisa estar na tela, no aparelho ou na Máquina até a pessoa digitar por cima, responder a uma pergunta que dizia que ele se perderia ou outra pessoa mudar a Máquina.

O verificador não presume o que o Editor faz. Ele anota toda pergunta exibida, e só o Editor a encerra. A resposta pode chegar depois de digitar, depois de outra pergunta ou duas vezes. Um aceite só vale se o Editor responder `accepted`, uma vez, e só para o que a pergunta disse. Salvar e fechar e Sobrescrever não dispensam texto nenhum, mesmo que a pergunta dissesse que sair o perderia. Ele confere também o número da pergunta, o que o Editor afirma que ficou ou que não apagou, e se cada ação oferecida fez o que o nome diz. Salvar e fechar precisa enviar, e não só fechar.

Em cada pergunta de sair ele confere que uma linha só da tabela de [Fechar](#fechar) vale, e que ela não fala de um envio que não existe. Entre um passo e outro da sequência, ele não aceita `closingAfterSave` verdadeiro sem envio em curso. Dentro de um Salvar e fechar, entre um envio e o seguinte, o valor continua verdadeiro (`wordsTypedAtTheEndGoInAnotherSend`).

Um texto digitado enquanto uma leitura está em curso é devido, mesmo igual à última resposta.

As sequências completas repetem todas as combinações de poucos passos. As sorteadas repetem poucos tipos de passo por vez, agrupados por chave, envio, escolha, pergunta, ações e respostas atrasadas. São 38.895 sequências: 21.395 completas e 17.500 sorteadas.

#### Limites conhecidos

- Se a identidade mudou logo depois de uma gravação sem confirmação, ou de uma consulta com o aparelho bloqueado, `durable` pode continuar falso e a saída avisar que o texto se perde, mesmo com a cópia no aparelho. Se o texto nunca chegou a ser guardado, `endVisit()` também recusa depois que o disco volta. `draftError` diz a causa. Os textos estão em [Fechar](#fechar). Só resta copiar o texto ou descartar, e o descarte não apaga uma cópia que o Editor não reconhece.
- `copiesUnchecked` pode continuar verdadeiro na pergunta de sair depois que o aparelho volta a ser lido.
- `remainder` pode ser `nil` depois de Salvar e fechar mesmo que uma cópia do texto já salvo tenha ficado, porque a chave de índice faltou ou o aparelho estava bloqueado quando a resposta chegou. A abertura seguinte confere essa cópia.

#### Contato com a fatia Identidade

O Editor não altera a identidade da Máquina nem os índices de Drafts. Os pontos em comum são `DraftStore.resolve`, que usa `Identity(scope, path)` e os dados de `Inventory.readable`, e as chaves de índice que os testes trocam para criar várias cópias. Se um arquivo passar a ter mais de um índice, `copies` e `choose` precisam continuar a ver o mesmo conjunto.

#### Regras de conflito, escolha, saída e envio

| Regra | Teste |
|---|---|
| Cada ação do conflito diz por que não vale, inclusive o outro caminho. Sem cópia possível, só Recarregar vale | `conflictSaysWhyNeitherActionWorks`, `conflictNamesTheOtherPath`, `onlyReloadWorksWithoutACopy` |
| Desfazer a edição encerra a pergunta de conflito, e toda ação oferecida responde | `undoingAnswersTheConflict` e a conferência de resposta nas sequências de `LossTests` |
| A escolha distingue os quatro resultados | `choiceTellsFourResultsApart`, `failedReadingAfterLeftoversKeepsTheDecision`, `choiceTellsHowFarItWent` em Drafts |
| Apagar as sobras usa referências relidas, uma cópia nova não entra na decisão antiga e digitar volta a perguntar | `deletingLeftoversUsesFreshReferences`, `newCopyIsNeverPartOfAnOldDecision`, `typingAfterLeftoversAsksAgain` |
| Fechar interrompe a primeira leitura e a verificação | `closingInterruptsTheFirstReading`, `closingInterruptsVerification` |
| Fechar interrompe Recarregar, mas espera a troca local já iniciada | `closingInterruptsReload`, `closingWaitsForTheLocalExchange` |
| Cópias em disputa sem texto novo fecham sem pergunta, e sair conserva a tentativa | `untouchedCopiesCloseWithoutQuestion`, `disputedExitPreservesAttempt` |
| Texto fora das cópias pergunta antes de sair, e a escolha já guardada permanece | `textBesideCopiesAsksBeforeLeaving`, `leavingKeepsAStoredChoice`, `disputedSequencesKeepUnseenText` |
| A conta do que a escolha apaga confere com o que sai do aparelho | `lossCountsWhatIsErased`, `deletingLeftoversUsesFreshReferences`, `answerToTheOpenQuestion` |
| Repetir a escolha nunca gera conflito com o próprio envio | `repeatedChoiceNeverConflictsWithItsOwnUpload`, `unknownChoiceKeepsItsOrigin` |
| Um conflito real continua depois de repetir a escolha | `realConflictSurvivesRepeatedChoice` |
| Uma chave que vai e volta nunca apaga o rascunho | `returningKeyNeverErasesDraft`, `intermittentKeyKeepsUnseenText` |
| Quando a Máquina volta a ter o texto recuperado, o aviso de recuperado some junto com a cópia | `nothingRecoveredAfterMachineReturns` |
| Aparelho bloqueado não é falha de disco | `lockedDeviceIsNotADiskFailure`, `inventoryTellsLockFromDiskFailure` em Drafts |
| Depois de sair, `remainder` diz o que ficou | `leavingSaysWhatStayed` |
| Uma cópia nunca mostrada, com texto idêntico, não pede escolha | `identicalUnseenCopyNeedsNoChoice` |
| Envio desfeito não tem o que sobrescrever. Recarregar não é oferecido sobre cópia ilegível deste arquivo, e a de outro caminho não o prende. Toda ação oferecida responde | `undoneSendHasNothingToOverwrite`, `reloadIsNotOfferedOverAnUnreadableCopy`, `unreadableCopyOfAnotherPathDoesNotHoldReload`, `everyOfferedActionAnswers` |
| Redigitar e desfazer não perde texto | `retypingKeepsUnseenText` |
| Uma confirmação antiga não apaga cópia que ninguém viu | `oldConfirmationCannotEraseAnUnseenCopy`, `sequencesAboutChoicesKeepUnseenText` |
| Texto desfeito que não pode ser guardado faz sair perguntar | `undoneTextAsksWhenItCannotBeKept`, `sequencesAboutSendsKeepUnseenText` |
| Escolha guardada que a chave escondeu fica sem conferir, não concluída | `hiddenChoiceIsStoredUnchecked`, `hiddenChoiceIsNotFinished` em Drafts |
| Uma conferência lenta não prende a escolha | `slowCheckDoesNotHoldTheChoice` |
| Sair diz o que acontece com a cópia, inclusive quando as cópias já se foram | `leavingSaysWhatHappensToTheCopy`, `leavingAfterTheCopiesAreGoneSaysSo` |
| A cópia continuada pelo texto explica o número de cópias apagadas | `continuedCopyExplainsTheNumber` |
| O editor fechado sai da memória antes de a leitura responder | `closedEditorLeavesMemoryBeforeTheAnswer` |
| Uma leitura pedida antes de uma edição não a apaga | `readingAskedBeforeAnEditDoesNotEraseIt` |
| Uma repetição que falha depois de apagar uma cópia mantém a escolha guardada | `failedRepetitionKeepsTheStoredChoice` |
| A resposta a uma pergunta não cobre texto digitado depois, mesmo atrasada ou repetida | `answerToLeaveDoesNotCoverLaterText`, `confirmationDoesNotCoverLaterText`, `lateAnswersKeepUnseenText`, `sequencesAboutQuestionsKeepUnseenText` |
| Uma tecla durante a espera da resposta mantém o texto | `keystrokeDuringTheWaitKeepsItsText` |
| Em disputa, o texto desfeito depois de um envio sem resposta conta como perda | `disputeCountsUndoneTextAfterAnUnknownSend` |
| Uma resposta antiga da Máquina com o mesmo texto guarda uma cópia | `oldAnswerWithTheSameTextKeepsACopy` |
| Outra cópia no lugar da escolhida não conta como escolha concluída | `anotherCopyIsNotTheChosenOne` em Drafts |
| Uma leitura do aparelho que falha conserva o resultado anterior da escolha | `failedReadingKeepsTheEarlierResult` |
| Sair durante o envio de um texto guardado conserva o texto, mesmo que o envio consuma a cópia | `leavingAStoredSendKeepsTheText` |
| O verificador acusa resposta que vale mais de uma vez ou além do que a pergunta mostrou, perdas raras e afirmações falsas sobre as cópias | `Witness.swift`, com as mutações de `mutations.py --round5` |
| A sequência mínima de redigitação não perde texto | `shortestLossByRetyping` |
| Uma escolha que não perde nada dispensa alerta | `choiceWithoutLossNeedsNoAlert` |
| Se o envio consome a cópia, o Editor grava o texto de novo | `leavingDuringASendKeepsRetypedText`, `unconfirmedSettlementStoresTheTextAgain`, `mismatchAfterASendKeepsTheText` |
| Sair não promete uma cópia que o Editor não consegue ver | `leavingNeverPromisesACopyItCannotSee` |
| Recarregar recusado conserva a leitura feita da Máquina | `refusedReloadRemembersTheMachine` |
| O texto digitado e desfeito durante uma leitura não é substituído pela resposta | `undoneDuringAReadingIsNotReplaced`, `undoneDuringAnEqualReadingKeepsACopy`, `lateAnswersKeepRetypedText`, `sequencesAboutAnswersKeepUnseenText` |
| O texto redigitado durante um envio fica guardado, e Salvar e fechar pergunta se não conseguir guardar | `retypedDuringSaveAndCloseKeepsACopy`, `retypedDuringSaveAndCloseAsksWhenItCannotBeKept`, `retypedDuringASaveKeepsACopy`, `wordsTypedWhileTheSaveSettlesKeepACopy`, `lateAnswersKeepRetypedText` |
| Uma pergunta só vale para o editor e a abertura que a fizeram | `questionBelongsToTheEditorThatAsked`, `questionBelongsToTheOpeningThatAsked`, `choiceBelongsToTheEditorThatAsked` |
| Salvar volta quando termina o envio de outra abertura. O próprio envio ainda exige a comparação | `saveReturnsWhenTheOtherSendEnds`, `nextWriteNoticesTheOtherSend`, `ownSendStillWaitsForTheComparison` |
| Salvar e fechar envia, e não só fecha | `Witness.swift`, com as mutações `never-sent` e `never-sent-generated` |
| Salvar volta a funcionar depois que a chave de índice muda | `saveWorksAgainAfterTheIndexChanges` |
| Uma sobra que a chave esconde com o alerta aberto não deixa nada a apagar | `hiddenLeftoverLeavesNothingToErase` |
| Aparelho sem conferir não é aparelho vazio | `uncheckedDeviceIsNotAnEmptyOne` |
| A resposta `changed` diz o que mudou | `changedAnswerSaysWhatChanged` |
| Com o aparelho bloqueado quando a resposta se perde, o texto desfeito conta como edição posterior até a conferência terminar | `undoneTextWaitsForALockedCheck`, negativo `E2-undo` |
| Depois de um Salvar confirmado, o editor segue a Máquina, mesmo que apareça um envio antigo de outro caminho | `savedTextIsNoLongerLocalInput`, negativo `saved` |
| Uma resposta da Máquina que chega junto com o fim da visita não muda nada | `answerAtTheEndOfTheVisitChangesNothing`, negativo `E7-late` |
| Textos idênticos sem pendência viram um só exemplar, sem pergunta | `identicalCopies`, negativo `E12-references` |
| Sair não conta a cópia que o envio vai apagar, inclusive a de um envio anterior ou em disputa | `leavingDoesNotCountTheCopyTheSendWillTake`, `leavingDoesNotCountTheCopyOfAnEarlierSend`, `disputeDoesNotCountTheCopyTheCheckWillTake` |
| O texto desfeito espera um envio que este editor não chegou a ver | `undoneTextWaitsForASendItCouldNotSee` |
| O texto desfeito sobrevive ao envio de outra abertura, escondido ou já concluído, e a leituras mais antigas que ele. Texto intocado segue a Máquina, e o próprio envio não conta como novidade | `undoneTextOutlivesAHiddenSendStillOnItsWay`, `newsOfASendOutlivesAnOlderReading`, `newsFromTheDeviceOutlivesAnOlderReading`, `newsDuringALockOutlivesAnOlderReading`, `undoneTextThatCannotBeKeptWaitsForAnotherSend`, `copyOutlivesAFirstReadingOlderThanTheSend`, `untouchedTextFollowsAReadingOlderThanTheNews`, `droppingTheRecoveredTextKeepsTheNews`, `newsBeforeTheFirstWordOutlivesAnOlderReading`, `newsDuringItsOwnSendOutlivesTheAnswer`, `ownSendIsNotNews` |
| `keepsCopies` não conta a cópia que está sendo enviada nem a que ninguém consegue ver | `keepsCopiesIsNotTheCopyBeingSent`, `keepsCopiesDoesNotCountTheSentOneInADispute`, `laterCopyNobodyCanSeeIsNotPromised` |
| Escolha adiada conta como mudança | `postponedChoiceIsAChange` |
| Salvar e fechar com texto redigitado termina, guardando a cópia e fechando ou perguntando | `retypedDuringSaveAndCloseKeepsACopy`, `retypedDuringSaveAndCloseAsksWhenItCannotBeKept` |
| Salvar e fechar que não enviou diz por quê | `refusedSaveAndCloseSaysWhy` |
| Depois do envio, pedir para fechar mais uma vez fecha ou pergunta pelo texto novo | `closingOnceMoreAfterSaveAndClose` |
| O pedido de fechar com um Salvar em curso dura até o segundo envio, acaba se a identidade mudar e envia o que foi digitado no fim | `requestToCloseOutlivesTheFirstOfTwoSends`, `requestToCloseEndsWithTheIdentity`, `wordsTypedAtTheEndGoInAnotherSend` |
| Cada pergunta de sair tem uma linha só na tabela de Fechar | `everyQuestionToLeaveHasOneRow`, `closingOnceMoreAfterSaveAndClose` e as sequências |
| A quebra de linha no fim também espera o envio de outra abertura | `finalLineBreakWaitsForAnotherSend` |
| Com outro envio sem resposta, conferir não muda nenhum byte do rascunho, e o formato lido espera o fim do envio | `readFormatWaitsForAnotherSend` |
| Após falha na leitura do conteúdo, Sair avisa que a cópia não pôde ser conferida, com ou sem envio | `unreadableCopyBeingSentIsNotPromised` |
| Com cópia ilegível vista só no inventário e envio em curso, Sair avisa que o texto em edição se perde | `inventoryDoesNotPromiseUnreadableCopyDuringSend`, `inventoryOnlyUnreadableCopyIsNotPromisedDuringOwnSave` |
| Sem envio, Sair avisa que as cópias vistas só no inventário continuam no aparelho e preserva o registro ilegível | `inventoryOnlyUnreadableCopyStaysWhenLeavingWithoutSend` |
| O aviso de um envio concluído sem leitura em curso protege o texto desfeito | `newsWithoutAReadingKeepsUndoneText` |
| O texto desfeito sobrevive a um envio concluído por outra parte e a uma gravação sem confirmação sobre uma cópia posterior | `undoneTextOutlivesASendSomeoneElseSettled`, `unansweredWriteMayHaveReplacedALaterCopy` |
| A cópia volta a contar depois do bloqueio, o envio consumido dá a base, a ação que não pôde enviar pergunta de novo, mudanças de identidade e de cópias são ditas e uma leitura sem resposta conserva o texto desfeito | `copyCountsAgainAfterALockedCheck`, `consumedCopyFoundAfterALockGivesItsBase`, `anActionThatCouldNotSendAsksAgain`, `changedIdentityIsAChange`, `changedCopiesComeBeforeTheIdentity`, `undoneDuringAReadingThatBringsNothingKeepsACopy` |

`mutations.py` agrupa parte dos negativos em `--round3`, `--round4`, `--round5` e `--round6`.

### Limite com a cópia ilegível descartada

- Se o envio nunca foi publicado e a cópia ilegível foi descartada após perder a chave, a ausência do registro pode ser interpretada como publicação. A base provisória causa conflito falso contra o original, sem perda do texto. O Editor não distingue essas causas de remoção.

### Provas da conferência após reabertura

O teste de sequências percorre 116 caminhos. São 80 combinações de cinco desfechos (publicação, recusa, verificação, abandono e coincidência de texto), reabertura, edição posterior, queda na releitura e mudança de terceiro. Outros oito caminhos combinam descarte ou recarga, reinício e nova mudança. Quatro verificam o abandono sem digitação enquanto a Máquina muda, com e sem pendência por outro caminho e queda da primeira leitura. Os 24 restantes variam o instante da gravação de 1 s (antes da conclusão, antes da releitura, durante a leitura ou depois da queda), reinício e publicação com ou sem restauração por terceiro ou recusa. Conferem o texto enviado e a versão, o conflito diante de mudança, a base da primeira edição após conciliação limpa e a ausência de cópias após sucesso ou descarte. O reinício em Linux cria outro Editor, outra visita e outro ator de Drafts sobre os mesmos registros em memória. A interrupção real do processo continua para aparelho. `memoryChoiceKeepsConcurrentInput` testa a tecla durante a confirmação da memória, que permanece editável. `storedChoiceRejectsConcurrentInput` e `storedChoiceStaysReadOnlyThroughInventory` cobrem separadamente a recusa de entrada durante a confirmação da cópia guardada.

| Critério | Teste |
|---|---|
| Reaberto com tentativa, o envio fica bloqueado, e a verificação exige geração válida | `reopenedRetryGate`, `verificationNeedsGeneration` |
| Leituras que falham e gravação local que falha mantêm o bloqueio e o texto | `reopenedRetryGate`, `failedFlushWhileVerifying` |
| Depois de reabrir, a base antiga não é usada, e uma publicação recusada mantém a original | `noOldBaseAfterReopening`, `thirdRestoresEarlierPublication`, `rejectedPublicationKeepsOriginal` |
| Um terceiro que restaura uma publicação anterior não dispensa o conflito | `thirdRestoresEarlierPublication` |
| Um conteúdo de terceiro durante a verificação abre conflito | `thirdDuringVerification` |
| Depois de um Salvar conferido não sobra rascunho fantasma | `noGhostAfterVerifiedSave` |
| A cópia recriada após reiniciar usa a base publicada e o tamanho exato dos bytes enviados | `noOldBaseAfterReopening`, `recreatedBaseAcrossRestart`, `recreatedBaseUsesExactSentBytes` |
| O abandono sobrevive à leitura que falha e não recaptura o hash pendente | `abandonSurvivesFailedRead`, `abandonDoesNotRecapturePendingHash` |
| A gravação antes da resposta herda a base nova | `autosaveBeforeResponse` |
| A confirmação de cópia guardada recusa digitação até terminar, inclusive na leitura do inventário | `storedChoiceRejectsConcurrentInput`, `storedChoiceStaysReadOnlyThroughInventory` |
| A escolha de cópia guardada que falha libera a digitação | `storedChoiceFailureUnlocksInput` |
| A escolha do texto em edição conserva a digitação feita durante ela | `memoryChoiceKeepsConcurrentInput` |
| Após abandono, texto igual ao enviado adota a versão lida, com ou sem reabertura e queda | `abandonedTextMatchesSent` |
| Sem abandono, um terceiro com o mesmo texto da edição atual vira a base | `thirdMatchesCurrentText` |
| Depois de reiniciar, a próxima edição parte da versão conciliada | `reopenAfterCleanReconciliation` |
| Um conteúdo diferente continua em conflito | `differentTextStillConflicts` |
| Descartar o recuperado ou recarregar encerra a verificação | `discardEndsVerification`, `reloadEndsVerification` |
| A gravação entre a conclusão e a releitura mantém a base publicada | `journalKeepsSettledBase`, `autosaveBeforeVerificationRead`, `autosaveBeforeResponse` |
| Abandonar sem entrada local não cria rascunho | `cleanAbandonHasNoDraft` |
| Salvar confirmado encerra a verificação anterior | `successClearsPriorVerification` |
| O abandono espera o inventário e descarta o hash retido | `abandonmentWaitsForInventory`, `abandonmentDropsRetainedHash` |
| CRLF e ausência de quebra final valem após abandono ou coincidência com terceiro | `reconciledFormat` compara os bytes enviados após trocar a segunda linha |
| A divergência mantém texto, formato e conflito | `divergentFormatStaysLocal` |
| Todos os caminhos da sequência de publicação | `shortPublicationSequences` |
| A tecla durante a confirmação da memória permanece | `memoryChoiceKeepsConcurrentInput` |
| Sem geração válida, a verificação não termina | `verificationNeedsGeneration` |
| Um Salvar comum depois de um Salvar e fechar que falhou salva e não fecha | `plainSaveAfterFailedClose` |
| Divergência de identidade numa resposta de sucesso não vira Salvo | `mismatchOnSuccessfulResponse` |
| Gravação local que falha durante a verificação impede encerrar e não perde o texto | `failedFlushWhileVerifying` |

O caminho público impede Salvar enquanto houver verificação. Para provar a defesa de `saved` separadamente, `successClearsPriorVerification` injeta uma referência antiga no ator de teste depois da admissão, com a resposta de Salvar suspensa. `abandonmentWaitsForInventory` e `abandonmentDropsRetainedHash` exercitam a interface pública. Cada retirada precisa produzir falha de expectativa.

### Provas da verificação de publicação em Linux

| Critério | Teste |
|---|---|
| A publicação verificada deixa o texto limpo, sem cópia, e o Salvar seguinte usa a base nova | `verifiedPublication` |
| A verificação com edição posterior, leitura que falha, recusa com os bytes enviados, quedas repetidas e texto igual ao anterior da Máquina chega à base certa | `verifiedWithNewerEdit`, `verificationSurvivesReadFailure`, `sentBytesOnMachineSettleRefusal`, `repeatedDropsKeepAttempt`, `laterEditMatchesPreviousMachine` |
| A gravação antes da resposta já leva a base nova | `autosaveBeforeResponse` |
| A gravação antes da leitura de verificação leva o hash certo, e os metadados novos avançam a revisão | `autosaveBeforeVerificationRead` |
| Um terceiro conteúdo abre conflito por tamanho ou hash, nunca só pelos segundos | `verifiedAgainstThirdContent`, `newerInputAgainstThirdContent`, `sizeOrHashConflict` |
| Envio que não saiu mantém a base | `notSentKeepsBase` |
| O diário grava durante a leitura remota | `journalDuringRead` |
| Ao voltar a leitura vale o texto mais novo, e a própria cópia não vira disputa | `latestOnReadReturn`, `retryOwnCopy` |
| Depois de descartar o ilegível ou recuperar a chave, o texto em memória é guardado sem conflito falso | `recoveryAfterDiscard`, `lossAndRecovery` |
| Falha de gravação durante a conferência conserva o texto e é informada | `refreshWriteFailure` |
| Cópia nova depois de resultado incerto exige escolha revalidada | `unknownThenTwoCopies`, `deferAndRevalidate` |
| A escolha entre cópias: restaurar, continuar, publicação pendente, duas publicações, textos idênticos e falha que conserva a memória | `restoreWhileEditing`, `restoreStoredChoice`, `continueActualCopy`, `chooseWithPublication`, `twoPublicationsBlockChoice`, `identicalCopies`, `deferAndRevalidate`, `failedChoicePreservesMemory`, `unknownThenTwoCopies` |

A tecla durante a leitura local de `retryRead` tem teste próprio em `typingDuringRetryRead`. A leitura local fica retida enquanto uma tecla chega após a nova leitura da Máquina.

### Pontos em aberto

Perguntas em aberto para Salvar, sem decisão neste contrato.

- Quem coordena a reserva de N se o diário já gravou N+1 antes de `beginSave(N)`?
- Quem conclui a tentativa sem marca de publicação como não enviada na reabertura e em que momento libera Salvar?

Outros pontos para acompanhamento.

- Geração consumida quando a divergência de identidade coincide com o sucesso remoto.
- Pergunta de saída ainda aberta quando termina o envio.
- Notificação de alterações assíncronas. A composição ainda precisa consultar o estado.
- A fila local ordena a conclusão. O desbloqueio isolado do aparelho não pode causar conflito.
- Arquivo ausente permite consultar a cópia local. Outros erros iniciais exigem nova leitura.
- Integração da saída que preserva o texto com os rótulos da futura tela em caso de pendência ou divergência.
- Distinção entre espera pela reserva e envio em curso.
- Apresentação de cópias que reaparecem sem rede. A releitura local precede a consulta remota. A apresentação automática fica para a integração.

## Limites e diferenças

- O Kotlin absorve falhas locais. Aqui a falha local gera aviso, e uma falha de leitura nunca é tratada como ausência. Digitar o texto da Máquina limpa o estado, mas não atualiza silenciosamente a versão original do rascunho. A confirmação de descarte usa a última leitura. A edição exige leitura remota. Arquivo ausente admite consulta da cópia local.
- A composição obtém `DraftScope(attempt)` da mesma inscrição em Machines e o `DraftStore` de `DeviceStorage.drafts()`. Nenhuma tela liga os dois ainda. Só os testes usam acesso interno para preparar dados sintéticos e simular o resultado da publicação. Não se cria identidade alternativa no produto.
- Não se exercitou rede, SFTP, armazenamento físico, comandos de publicação, escolha de sobrescrita, autenticação ou tela. As provas sobre não envio, remoção seletiva e sobrevivência à rotação das chaves em disco estão em [Drafts](../Drafts). Os testes daqui observam a repercussão no Editor. T20, T22, T23, T25, T35, T36 e T39 ainda exigem as integrações descritas no mapa.

## Mapa de aceitação

| ID | Design | Comportamento em Linux | Mac e aparelho |
|---|---|---|---|
| P-110 | A4, A8 | `modesAndFocus` abre Markdown em prévia e mantém a edição ao alternar. `retrySameBytes` não oferece conteúdo no erro. | No Mac, integrar prévia e painel. No iPad, expandir, redimensionar e girar sem perder texto ou foco. |
| P-111 | A4 | `sizeAtEveryStep` usa tamanho da entrada ou do alvo, do arquivo aberto e dos blocos, com 1 MiB inclusive. | Testar arquivo e link por SFTP e o aviso com tamanho. |
| P-112 | F3 | `retrySameBytes`, `lineEndings` distinguem permissão e UTF-8 inválido. NUL em UTF-8 válido é texto. | Ler aviso pelo VoiceOver, fechar sem repetir. |
| P-113 | A8 | `retrySameBytes` conserva bytes não UTF-8 do caminho sem consultar a pasta. | Derrubar enlace e impedir a listagem durante a reconexão real. |
| P-114 | A4, A8, F3 | `conflictKeepsOriginalBase` recusa entrada durante recarga. | Fonte, teclado, IME, autocorreção, posição e visibilidade de Salvar exigem a tela. |
| P-115 | F3, H8 | `statusAndNewerText`, `leaveOptions`, `newBlockBeforeSave`, `conflictKeepsOriginalBase` distinguem os cinco estados e disponibilidade. | Ponto no título, comando de teclado e anúncio único de cada mudança. |
| P-116 | H2 | `lineEndings`, `pasteUsesOnlyInsertedRange` conferem os bytes, inclusive CR isolado antes e depois do trecho inserido. | Confirmar seleção e múltiplas substituições pelo teclado do sistema. |
| P-122 | H2, H5 | `statusAndNewerText`, `saveAndCloseWaits` preservam edições posteriores e a nova base. | Com Salvar, digitar durante envio e verificação, manter foco quando surgir a faixa. |
| P-123 | F3, H8 | `leaveOptions`, `saveAndCloseWaits`, `failedSaveAndClose` aguardam sucesso e conservam erros e conflitos. | Voltar por gesto, tecla e alertas, incluindo a espera da reserva em 11.4. |
| P-125 | H2, H8 | `visitMismatch`, `mismatchWhileSaving`, `failedSaveAndClose` mantêm o bloqueio e o texto para copiar. | Renegociação SSH real, impressões e Copiar todo o texto. |
| P-126 | A4, A8, S5 | `staleOpening`, `oneSecondAndExit`, `slowAndFailedDisk`, `modesAndFocus` cobrem T21 no limite do Editor. | Janelas reais, ciclo de vida, interrupção do processo, Keychain, bloqueio e backup descritos em Drafts. |
| P-127 | S5, H10 | `recoveryAndConsent`, `equalAndUndo`, `unknownThenTwoCopies`, `restoreWhileEditing`, `lossAndRecovery` cobrem recuperação, T35 e T39. | Matar o app e reabrir com aviso, testar falha temporária e definitiva e troca de geração no aparelho. |
| P-128 | H5, H7, H8, H10 | `pendingAcrossAliases`, `damagedDestinationOnly`, `privateDiagnostics`, `recoveryAndConsent` cobrem inventário, descarte e privacidade. | Faixa em Arquivos sem editor aberto, Ajustes, verificação por Salvar, logs, restauração e miniaturas sem sentinelas. |

## Tela iOS

A composição de Arquivos cria um `EditorSession` para a abertura e passa o
mesmo objeto ao `EditorScreen` quando muda de pilha para painel. `File`
leva o nome exibido, a Máquina, os caminhos original e resolvido em bytes,
o tamanho listado e a cena. `EditorVisit` recebe o leitor e Salvar da
Sessão. O editor não estabelece conexão por conta própria. O retorno
`Actions.closed` autoriza retirar a rota e entrega o aviso de saída
quando houver. A composição encaminha também o gesto de voltar a
`EditorSession.close()`.

`EditorDrafts.open(on:)` usa a instalação de Proteção e o escritor
compartilhado de `DeviceStorage`. A pasta do diário recebe proteção completa
e exclusão do backup. O diário cifrado usa as chaves da instalação.
Inatividade e segundo plano chamam `inactive()`. O app solicita tempo de
execução para concluir a gravação no segundo plano. A proteção da
miniatura cobre a janela da cena, inclusive as folhas abertas. Uma interrupção abrupta continua sujeita ao intervalo de
gravação do pacote.

Depois de **Decidir depois**, o campo mostra o arquivo da Máquina. Se
a pessoa digitou e ainda há texto em edição na memória, **Copiar o meu
texto** copia essa edição. **Copiar todo o texto** copia o texto mostrado.
O menu e o aviso de saída usam a mesma ação.

Quando uma ação da pessoa troca o texto do campo, o Editor encerra a
composição do teclado e instala o texto escolhido antes de aceitar outra
tecla. A composição anterior não é gravada como alteração do novo texto.
Desfazer e refazer operam sobre uma edição do campo. As atualizações que
apenas conferem a edição ou mudam seu estado preservam a composição.

A sessão conserva uma única instância de `UITextView`, com a seleção e
o histórico de desfazer. No iOS, o ator do Editor usa o executor principal
para aceitar a alteração de texto no mesmo turno do teclado. A leitura,
o envio e o disco continuam em seus adaptadores. A tela consulta instantâneos
para atualizar a apresentação durante as operações. Cada toque de
confirmação usa a `Question` exibida, inclusive quando a pessoa continua
digitando. A saída oferece copiar todo o texto quando o inventário contém
cópia ilegível ou a última conferência das cópias falhou.

As ações opcionais encaminham a cena já aberta, outro caminho do mesmo
arquivo, Ajustes e os detalhes da identidade. Salvar informa a espera pela
reserva e o caminho da reserva recusada. O verificador recebe a referência
de publicação e relata o resultado. O Editor consulta o diário e relê o
arquivo após a ação de Salvar. Arquivos apresenta pendências com o editor
fechado. Ajustes apresenta e descarta rascunhos ilegíveis com a confirmação
de Drafts. A composição da Sessão apresenta aprovação e os detalhes da
identidade.

Em Debug, `-sample-editor` abre o mesmo Editor e o mesmo diário
com uma Máquina de exemplo. Os testes de `EditorUITests` usam a origem
controlada em iPhone e iPad. As capturas ficam anexadas aos resultados dos
testes. A prova de matar e reabrir suspende o relógio periódico do exemplo
para que a cópia dependa da gravação acionada pela inatividade da cena.

## Kotlin

Referências em `core/src/test/kotlin/tech/intrador/tailterm/files`. Cada nome aparece na tabela de seu arquivo. Casos de publicação ficam com Salvar, conforme o [ADR 0002](../../docs/adr/0002-save-replaces-with-mv-on-the-same-connection.md).

### FileBrowserEditorTest

| Teste | Prova ou responsabilidade |
|---|---|
| `markdownOpensInPreviewAndPlainTextOpensInEdit` | `modesAndFocus` |
| `aboveLimitIsRefusedFromTheListingButExactlyOneMibOpens` | `sizeAtEveryStep` |
| `aListedLinkUsesItsListedTargetSizeForTheRefusal` | `sizeAtEveryStep` |
| `crlfPasteUsesTheFilesLineBreakWithoutChangingAnExistingCarriageReturn` | `pasteUsesOnlyInsertedRange` |
| `pastingBeforeALiteralCarriageReturnKeepsItInACrlfFile` | `pasteUsesOnlyInsertedRange` |
| `pastingBeforeALiteralCarriageReturnKeepsItInAnLfFile` | `pasteUsesOnlyInsertedRange` |
| `leavingDirtyTextCanContinueEditingOrDiscardWithoutWriting` | `leaveOptions` |
| `saveAndCloseSavesThenLeaves` | `failedSaveAndClose` |
| `saveAndCloseWaitsForASaveInFlightAndSavesWhatWasTypedSince` | `saveAndCloseWaits` |
| `aSaveAndCloseThatFailsStaysInTheEditorWithTheErrorAndTheText` | `failedSaveAndClose` |
| `aSaveAndCloseOverADroppedConnectionStaysInTheEditorWithTheText` | `failedSaveAndClose` |
| `aSaveAndCloseDroppedDuringItsWriteStaysInTheEditorWithTheText` | `failedSaveAndClose` |
| `aSaveAndCloseThatConflictsShowsTheConflictWarningInTheEditor` | `failedSaveAndClose` |
| `cancellingAConflictKeepsTheDraftAndTheConflictAndWritesNothing` | `conflictKeepsOriginalBase` |
| `reloadingFromTheConflictWarningReplacesTheTextWithoutASecondStep` | `conflictKeepsOriginalBase` |
| `overwritingFromTheConflictWarningSavesOverTheChangedFile` | `delegateConflictDecision` entrega a intenção. Salvar confirma e publica. |
| `theStatusReadsUnsavedThenSavingThenSaved` | `statusAndNewerText` |
| `aChangedHostKeyStillWarnsAfterTheOwnerKeepsTyping` | `visitMismatch` |
| `aMismatchOnReconnectReplacesTheDisconnectedSaveNotice` | `failedSaveAndClose` |
| `aMismatchOnReconnectReplacesTheDisconnectedReloadNotice` | `visitMismatch` |
| `retryReadOpensTheSameMissingFileAfterItReturns` | `retrySameBytes` |
| `retryReadReconnectsAndOpensTheSameFileEvenIfTheListingCannotReload` | `retrySameBytes` |
| `aFileThatGrewAfterListingIsRefusedByTheRead` | `sizeAtEveryStep` |
| `nonUtf8AndPermissionRefusalsCanCloseWithoutRetrying` | `retrySameBytes` |

### EditorDraftTest

| Teste | Prova ou responsabilidade |
|---|---|
| `unsavedTextComesBackWhenTheFileIsOpenedAfterTheAppWasStopped` | `recoveryAndConsent` |
| `aDraftIsOnlyForItsOwnFileAndMachine` | modesAndFocus e roundTripAndIsolation em Drafts. |
| `savingARecoveredDraftWritesItAndForgetsIt` | `statusAndNewerText` |
| `aSaveThatFailedKeepsTheDraft` | `failedSaveAndClose` |
| `textTypedDuringASaveIsKeptOverTheVersionJustSaved` | `statusAndNewerText` |
| `discardingOnTheWayOutForgetsTheDraft` | `leaveOptions` |
| `discardingARecoveredDraftShowsTheMachinesTextReadyToEdit` | `recoveryAndConsent` |
| `aDraftOverAFileChangedSinceIsAConflictAndWritesNothing` | `conflictKeepsOriginalBase` |
| `aDraftTheMachineAlreadyHoldsIsNotOffered` | `equalAndUndo` |
| `typingBackToTheSavedTextForgetsTheDraft` | `equalAndUndo` |
| `aVisitEndedWithoutAChoiceKeepsWhatWasJustTyped` | `oneSecondAndExit` |
| `typingDoesNotWriteOnEveryKey` | `oneSecondAndExit` |
| `theStoreIsNeverUsedOnTheThreadTheEditorTypesOn` | `slowAndFailedDisk` |
| `aRecoveredDraftTypedBackToTheMachinesTextIsNoLongerADraft` | `equalAndUndo` |
| `typingNeverSettlesAConflictWithTheMachine` | `conflictKeepsOriginalBase` |
| `aStoreThatFailsNeverKeepsTheFileFromOpeningOrBeingSaved` | slowAndFailedDisk e lossAndRecovery. A falha é avisada e a publicação insegura é impedida. |
| `removingAMachineForgetsItsDraftsAndNoOthers` | Drafts e Remover. selectiveRemoval cobre a parte local. |
| `aStoredDraftReadsBackAsItWasAndAnythingElseIsRefused` | Drafts. roundTripAndIsolation e bindingAndTamper cobrem o codec. |

### TextEditingTest

| Teste | Prova ou responsabilidade |
|---|---|
| `readTextReturnsAUtf8FileWithItsVersion` | lineEndings e conflictKeepsOriginalBase. O leitor fornece a versão dos bytes. |
| `aFileThatIsNotUtf8IsNotText` | `retrySameBytes` |
| `aFileAboveOneMibIsTooLargeWithItsSize` | `sizeAtEveryStep` |
| `savingChecksTheEncodedSizeIncludingCrlfAndTheFinalNewline` | Salvar. Publicação na Máquina. |
| `savingKeepsTheOriginalGroupWhenNewFilesInheritADifferentGroup` | Salvar. Publicação na Máquina. |
| `aRefusedGroupChangeLeavesTheOriginalUntouched` | Salvar. Publicação na Máquina. |
| `savingReplacesTheFileWithMvOnTheSameConnectionAndKeepsItsPermissions` | Salvar. Publicação na Máquina. |
| `overlappingSavesStageTheirOwnText` | Salvar. Publicação na Máquina. |
| `twoOrdinarySavesFromTheSameVersionOnlyPublishOneEdit` | Salvar. Publicação na Máquina. |
| `aSaveLeavesAnExistingLockAndTheOriginalAlone` | Salvar. Publicação na Máquina. |
| `savingAFileWhoseContentChangedOnTheMachineIsAConflictAndLeavesItAlone` | Salvar. Publicação na Máquina. |
| `savingDetectsChangedBytesEvenWhenSizeAndModificationTimeAreUnchanged` | Salvar. Publicação na Máquina. |
| `savingAFileWhoseModificationTimeChangedOnTheMachineIsAConflict` | Salvar. Publicação na Máquina. |
| `savingAFileUnchangedOnTheMachineSinceItWasReadSucceeds` | Salvar. Publicação na Máquina. |
| `savingAnUnchangedFileWithAPreEpochModificationTimeSucceeds` | Salvar. Publicação na Máquina. |
| `overwritingAfterAConflictReplacesTheChangedFile` | Salvar. Publicação na Máquina. |
| `savingKeepsLfOrCrlfAndThePresenceOrAbsenceOfTheFinalNewline` | `lineEndings` |
| `theEditorSeesLfBreaksWithoutTheFinalOne` | `lineEndings` |
| `aCarriageReturnJustBeforeACrlfBreakSurvivesAReadAndSave` | `lineEndings` |
| `aFileMixingLineEndingsIsSavedWithItsFirstStyle` | `lineEndings` |
| `fileNamesReachTheShellLiterally` | Salvar. Publicação na Máquina. |
| `aSymbolicLinkIsSavedThroughToItsFile` | Salvar. Publicação na Máquina. |
| `aFileTheLoginUserCannotReadIsPermissionDenied` | `retrySameBytes` |
| `aSaveIntoAFolderTheLoginUserCannotWriteIsPermissionDeniedAndLeavesTheOriginal` | Salvar. Publicação na Máquina. |
| `aReadOnlyFileIsNotReplacedEvenInAWritableFolder` | Salvar. Publicação na Máquina. |
| `aConnectionDroppedWhileTheTemporaryFileIsWrittenLeavesTheOriginalWhole` | Salvar. Publicação na Máquina. |
| `aConnectionDroppedJustBeforeTheReplaceLeavesTheOriginalWhole` | Salvar. Publicação na Máquina. |
| `aReplaceTheMachineRefusesToRunWhileTheConnectionLastsIsAFailedSave` | Salvar. Publicação na Máquina. |
| `aLaterSaveDoesNotTouchATemporaryFileLeftByADroppedConnection` | Salvar. Publicação na Máquina. |
| `aFailureWhileTheConnectionLastsRemovesTheTemporaryFile` | Salvar. Publicação na Máquina. |

## Reprodução no Linux

Usar o Swift 6.2.4, como na imagem do CI, e executar da raiz. A suíte também prepara os objetos de teste usados pelas mutações. O modo `--check-targets` roda no job Linux e confere que cada alvo aparece exatamente uma vez no código, sem compilar.

```sh
python3 -B contracts/Editor/mutations.py --check-targets
swift test --package-path ios/Packages/Editor -Xswiftc -warnings-as-errors
python3 -B contracts/Editor/mutations.py
```

Sem argumento, `mutations.py` executa todos os casos. Com nomes, só os pedidos. Ele limita cada compilação, ligação e execução de testes a 240 segundos e usa duas pastas temporárias, uma por execução paralela. Recompila todo o módulo Editor em cada caso e liga os objetos inalterados de testes e dependências do SwiftPM. Cada execução começa e termina com os testes citados pelos casos pedidos verdes. O comando Swift executa a suíte inteira. No meio, só conta uma retirada de proteção se o teste indicado executar e acusar o defeito. Erros de compilação e limites de tempo não contam.
