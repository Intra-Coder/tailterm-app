# Prévia de Markdown

Uma instância de `MarkdownPreview` por editor e por visita autenticada à Máquina. A tela entrega o texto atual por valor em `edit` e observa `PreviewState`. O analisador síncrono também está disponível em `PreviewDocument.parse` para ensaios fora da linha principal. O documento é imutável para a tela. Nenhum caminho abre URL, lê arquivo remoto, escreve no clipboard ou registra conteúdo, nome, caminho ou endereço.

## Critérios e provas

| Paridade | Linux, pela interface pública | Mac e aparelho |
| --- | --- | --- |
| P-129 · PR1, PR2, PR12, PR16–18 | `readingAnchors`, `referenceGap`, `stalePublication`, `positionsAndBlocks`, `latestDraft`, `androidVectors`, `tableCells`, `inertHTML`, `emptyAndHostile`, `deletedPositions` e `fullMiB`. A lista externa permite criação sob demanda. Posições em UTF-16, com CRLF e emoji. Em lacunas vale o bloco anterior, antes do primeiro vale o primeiro. | Ligar ao texto e cursor do Editor. Conferir PV1–3 e memória. |
| P-130 · PR13–15 | `looseItems`, `exactCode`, `nulPositions`, `nulInLanguage`, `codeLinePositions`, `positionsAndBlocks` e `androidVectors`. Níveis 1–6, tarefa opcional do item, cinco alertas, citação, linhas e linguagem opcional. | PV4, PV5 e PV7. Só o botão chama `copy()` e grava o resultado no clipboard. |
| P-131 · PR3–6 | `webSitesOnly`, `honestReview`, `reviewDestinations`, `inactiveLinks` e `inertHTML`. Revisão única, origem do toque e identidade do pedido conferidas. | PV8. Conferir IDNA no Foundation da Apple, folha longa, cancelamento e ausência de app compatível. |
| P-132 · R14, T24 | `localImagesOnly`, `byteLimitAndProgress` e `refusalAndRecovery`. Caminho da Máquina normalizado em bytes, ação de FileListing, metadados e limite também no bloco final. | Confirmar zero contatos externos e leitura pela visita real. |
| P-133 · PR10–11 | `imageRetryPolicy`, `retryAfterEdit`, `retryWhilePreparing`, `reconnectCancelsRetry`, `removedPathIsNotRetried`, `editDelaysUnrequestedRetry`, `cancelledCopyReturns`, `closeForgetsSources`, `lateDrop`, `readySurvivesDisconnect`, `readyIsNotCheckedAgain`, `otherPathsUseFreeSlots`, `clearJoinsCancelledRead`, `editCancelsRemovedPath`, `waitingImageReturns`, `undecodableSameFile`, `undecodableReports`, `undecodableAfterRemoval`, `fourAndCancellation`. Quatro vagas incluindo leituras canceladas até a conclusão. | Integrar Transfers, verificar interrupção, limpeza e aviso no aparelho. |
| P-134 · PR7–9 | `requestWhilePreparing`, `recheckKeepsFailure`, `recheckAfterSlowAnalysis`, `reconnectShowsRunningRecheck`, `recheckedByEdit`, `initialProgress`, `byteLimitAndProgress` e `demandAndOccurrences`. Estado por caminho. Alternativo integral e link por ocorrência incluindo tabela. | PV4, PV6 e PV9. Decodificar apenas cópia local e informar falha com o arquivo correspondente. |

## O que a tela recebe

- `edit` marca o documento anterior como desatualizado, invalida a revisão e cancela a análise. A substituta aguarda o encerramento da anterior e publica só se a geração continuar atual. `settled` espera a análise corrente. O estado inicial da análise é preparando. Após 300 ms, “Preparando a prévia…”. Em branco, só espaços ou só definições, “Nada para visualizar.”. Acima do limite, **Prévia indisponível**, “Este texto é grande ou complexo demais para a prévia. Você ainda pode editar.” e **Editar**. UTF-8 inválido cabe ao Editor.
- `blocks` em ordem de leitura. `source` é semiaberto. `block(at:)` e `position(of:)` usam índices dos blocos de primeiro nível. Em lista espaçada, `plainText` do item junta os parágrafos diretos com quebra de linha e exclui sublistas. Uma tabela contém cabeçalho e corpo, cada qual com linhas e células alinhadas e ajustadas à largura declarada. As marcas de HTML em linha são descartadas, preservando o texto entre elas. Blocos HTML e comentários são omitidos inteiros. Código mantém HTML literal. Cada NUL vira um único U+FFFD em texto comum, código em linha, bloco e linguagem do bloco, inclusive na cópia. As posições continuam no original. O texto completo permanece em Editar.
- Citação, **Marcado**, **Não marcado**. **Alerta: Nota**, **Alerta: Dica**, **Alerta: Importante**, **Alerta: Aviso**, **Alerta: Cuidado**. Marcador desconhecido continua em citação. **Bloco de código** ou **Bloco de código, {linguagem}**, **Linguagem: {linguagem}**, **CÓDIGO**, **Copiar código**.
- Desativar detectores automáticos e usar texto literal. Apenas `.review` permite `tap`. Em HTTP(S), a autoridade precisa ter host reconhecível. O sublinhado é aceito nas partes do nome, como em `meu_servico` e `my_bucket.s3.amazonaws.com`. O site exclui usuário e porta. A validação de IPv6 usa `inet_pton` localmente. Não consulta DNS. Host vazio, malformado ou com escape percentual é ambíguo e fica inativo, assim como um relativo. Barra invertida na autoridade também, porque há leitores que terminam o site nela e outros que não. Porta vazia (`https://example.com:/`) fica inativa de propósito: é rara, e o conferente só aceita dois-pontos seguidos de um número, sem adivinhar o que o outro app fará. Em `.inactive(visible:)` **a tela mostra só o texto do link**, sem papel nem aparência de link e sem o endereço. O endereço inteiro fica em Editar. O valor associado `visible` serve a diagnóstico e testes, não à tela. Nos demais esquemas, inclusive `app://banco.com/x`, `site` e `asciiSite` são nulos. Mostrar **Não é um site** e o endereço inteiro com as mesmas ações. **Abrir link em outro app?** mostra site e, quando diferente, forma ASCII, endereço visível completo da esquerda para a direita e **Cancelar** / **Abrir**. O botão confirma o identificador via `dismiss`. Só o endereço exato devolvido pode ir ao sistema. Em falha, “Não foi possível abrir o link em outro app.”. A tela conserva a mensagem de falha. Nunca apresentar HTML, criar prévia de URL ou buscar ícone do site.
- A cada documento publicado e após `reconnect()`, chamar `request` para as imagens próximas à área visível. `.idle` ainda não recebeu pedido. `.queued` aguarda uma vaga. `.starting` indica leitura iniciada sem bytes nem total conhecido. **Os três estados desenham o mesmo quadro**, “Carregando imagem…” sem números. Durante a preparação, um pedido do documento ainda exibido entra na fila e só começa se o caminho permanecer no novo documento. Pedidos com ocorrências de versões descartadas são ignorados. Em `.loading`, **Carregando imagem…** com o recebido de total, ou só recebido se o total for zero, ausente ou ultrapassado. **Imagem indisponível: {texto alternativo}** ou **Imagem indisponível** em até duas linhas para todas as causas. Papel de imagem, leitura integral e **Revisar link** quando aplicável em qualquer estado. **O VoiceOver não anuncia a troca entre indisponível e carregando causada por edição**, nem na ida nem na volta. O estado da imagem sozinho não diz a causa: a cada mudança, a tela consulta `recheckedByEdit` no `PreviewState` novo e, se for verdadeiro, só atualiza o quadro. Primeira leitura, reconexão, reabertura e reinserção devolvem falso, e a chegada da imagem encerra o sinal. O sinal trata só dessa troca, não da chegada da imagem. `undecodable` informa erro do decodificador local. Vale em qualquer fase até fechar e para qualquer ocorrência do caminho, inclusive de versão descartada, porque a URL identifica a cópia. Só é ignorado se essa cópia não for mais a pronta. O adaptador deve dar uma URL nova a cada download. `leave` cancela buscas, preserva prontas e invalida revisão. `close` encerra o editor e aguarda remoção das cópias. Ao fechar, a Prévia descarta também os metadados. Aviso de limpeza em caso de falha.

## Posição de leitura

Guardar `position(of: Anchor)` na saída para Editar. O resultado é o início em UTF-16 do trecho visível. Na volta, buscar `anchor(at:)` na versão nova com a posição atualizada pelo Editor. Para uma substituição, `anchor(at:afterReplacing:with:)` recebe diretamente a posição antiga, o intervalo UTF-16 antigo e o texto inserido. Uma inserção no ponto acompanha o texto que estava ali. Se a edição apagou o ponto, vale o início da substituição. Para várias edições, aplicar os deslocamentos no Editor e localizar uma só vez na volta.

`Anchor.path` usa índices a partir de zero em `blocks` e depois em `children`. Para uma lista simples, `[0, 79]` chega ao item 80. Para uma tabela, `[0, 1, 299]` chega à linha 300 do corpo, com todas as células juntas. A busca desce pelas sublistas e para na linha da tabela. No código, `codeLine` indexa `Code.lines` sem contar a cerca, mesmo com CRLF, CR e LF misturados ou emoji. Um bloco vazio tem uma linha vazia, cuja posição é o início do próprio bloco. O caminho só vale nessa versão. O teste `readingAnchors` insere e remove um título antes de cada exemplo. A tela usa `textParts()` para localizar cada trecho de título ou parágrafo por seu início no Markdown original. A posição inclui a sintaxe, os pares CRLF e as unidades UTF-16 dos emojis antes do trecho. Na volta, a tela procura o trecho que contém a posição atualizada.

## Quando repetir uma imagem

A falha fica visível até um dos eventos abaixo. Repetir o pedido sozinho não insiste na Máquina. Reconectar, sair e reabrir ou publicar uma versão sem o caminho e depois reinseri-lo liberam nova tentativa para qualquer falha de leitura. Em cada tentativa, conferir tipo e tamanho novamente e aplicar o teto também durante a leitura.

| Causa | Definitiva na mesma prévia e conexão, com o caminho presente? | O que libera novo pedido |
| --- | --- | --- |
| `stat` ausente, erro passageiro ou visita encerrada | Não | Edição, reconexão, reabertura ou reinserção |
| Falha de leitura ou queda durante o download | Não | Edição, reconexão, reabertura ou reinserção |
| Cópia não decodificável informada pela tela | Sim, enquanto o arquivo remoto for o mesmo | Edição com arquivo de tamanho ou data diferente, reconexão, reabertura ou reinserção |
| Falta de espaço neste aparelho, `ImageFailure.noSpace` | Sim | Reconexão, reabertura ou reinserção |
| Permissão negada ou tipo recusado por `stat` ou leitura | Sim | Reconexão, reabertura ou reinserção |
| Acima de 64 MiB nos metadados ou durante a leitura | Sim | Reconexão, reabertura ou reinserção |
| Referência proibida, sem caminho local válido na Máquina | Sim, nem chega ao adaptador | Corrigir a referência |

Para as falhas que admitem nova tentativa por edição, a imagem continua **indisponível** até 300 ms após o último `edit`. A análise já conta nesse prazo. Um pedido nesse intervalo fica guardado e entra na fila ao fim do prazo se o caminho permanecer no documento. Outra edição reinicia o prazo, exceto para o pedido que já entrou na fila. Sair ou reconectar cancela a espera. Uma cópia concluída após cancelamento não fornece metadados para a tentativa seguinte.

A conferência causada por edição é silenciosa. Depois do prazo, a imagem segue **indisponível**, com a falha anterior, enquanto espera pedido ou vaga, durante o `stat` e até o primeiro byte. Só então passa a `.loading`, ou direto ao resultado se nenhum byte chegar. Sem pedido, nada é lido, e o próximo `request` inicia a conferência. `request` não informa quem pediu: o que decide é o evento que liberou a tentativa. A primeira leitura e o pedido após reconectar, reabrir ou reinserir mostram o carregamento desde o início. Uma reconexão durante a conferência também passa a mostrá-lo.

Para a cópia não decodificável, a Prévia guarda o tamanho e a data de modificação que `stat` devolveu logo antes do download. Depois de uma edição, um novo pedido refaz só o `stat`, uma ida e volta, e volta a **Imagem indisponível** se os dois forem iguais. Só um tamanho ou uma data diferente causa novo download. A troca não é percebida quando o arquivo mantém o tamanho e a data, por exemplo duas gravações no mesmo segundo, já que o SFTP informa segundos inteiros, ou quando o servidor não informa nenhum dos dois. Nesses casos valem reconectar, reabrir ou reinserir. `undecodableSameFile` faz 20 edições com uma única leitura.

Falta de espaço é do aparelho, não da Máquina. O adaptador a informa como `.noSpace`, nunca como `.failed`, que seria baixada de novo a cada edição.

Uma queda comunicada depois de `reconnect` reaproveita o pedido em curso uma vez na conexão atual. Uma leitura cancelada ocupa sua vaga e seu caminho até retornar. Outros caminhos usam as vagas restantes. Uma cópia pronta continua disponível até fechar o documento, inclusive durante queda, reconexão e saída da prévia. Uma imagem pronta não é conferida de novo. Para ver uma versão nova, feche e reabra o arquivo. Identidade divergente apaga também as prontas, e a tela trata a leitura que falhar com `undecodable`. `readySurvivesDisconnect` prova a retenção da URL pela Prévia. A existência dos bytes no disco depende do adaptador.

## Integração da tela iOS

- A composição cria um `PreviewSession(path:machineName:downloads:)` por arquivo e visita autenticada. O modelo conserva as cópias prontas ao alternar modos. A composição chama `reconnect()` quando a visita recupera a conexão e `close()` ao fechar o arquivo ou encerrar a visita. O retorno de `close()` indica falha na limpeza. Uma visita com identidade divergente encerra o modelo anterior.
- `MarkdownPreviewScreen(session:text:position:onPosition:onEdit:openAddress:)` recebe o texto atual e a posição em UTF-16. `onPosition` devolve a posição de leitura, inclusive antes de `onEdit`. O Editor pode ajustar esse valor com as substituições antes de mostrar a prévia outra vez. A tela deixa a prévia ao desaparecer e mantém o documento anterior enquanto prepara o próximo. O Editor é responsável por conservar separadamente o cursor e o foco do teclado.
- `openAddress` recebe somente o endereço exato que o pacote liberou após confirmação. A composição pede ao sistema para abrir esse endereço e informa se conseguiu. O site inteiro quebra linha e rola junto com o conteúdo da folha. Cancelar e Abrir ficam fixos. Na falha, a folha mantém o site, o endereço e as ações para cancelar ou tentar mais uma vez.
- O índice de apresentação é montado fora da linha principal. Linhas de tabela, itens e linhas de código participam da rolagem vertical sob demanda com as âncoras do pacote. Acessibilidade usa cabeçalhos junto dos valores. Parágrafos e células usam trechos de até 2.048 caracteres exibidos, preservando a sequência de texto e formatação. Quebras simples contam como espaços e podem permanecer no mesmo trecho. Tabelas largas e código conservam a posição horizontal entre linhas. Links em parágrafos quebram entre grupos de texto quando o alvo de toque não cabe na linha.
- O quadro de imagem reserva altura antes da leitura. A miniatura só é decodificada a partir da cópia local perto do quadro visível. A tela pede novamente na volta ao quadro, e `request(_:returningToViewport:)` libera uma tentativa para uma falha passageira de leitura. As recusas definitivas e a cópia inválida continuam seguindo a política abaixo. Um caminho retirado fica fora dos estados do documento até voltar a aparecer. Uma cópia pronta reaproveitável fica emprestada até o fechamento. O estado conserva a ocorrência de falta de espaço e a tela mostra o aviso uma vez por visita ao arquivo.
- Em Debug no simulador, `-sample-preview` abre o pacote real com uma origem controlável. `PreviewUITests` exercita posição, estados do documento, formatação, cópia, revisão, andamento, repetição, falta de espaço e tabela nos dois aparelhos. As capturas ficam como anexos do XCTest. O esquema TailtermProva pula o exemplo. A prova de ponta a ponta depende da ligação com Editor, Sessão, Arquivos e Transfers.

## Origem das imagens

O protocolo `PreviewDownloads` recebe `RemotePath`, usa `Entry` e `FileError` de uma visita e devolve uma URL local emprestada. `stat` segue links simbólicos na mesma Máquina, como no Android, e informa os metadados do arquivo resolvido, inclusive tamanho e data de modificação. O resultado `Entry?` reserva `nil` para tipos especiais sem representação em `Entry.Kind` (FIFO, soquete ou dispositivo). Recusar sem leitura e sem repetir na edição. Um caminho ausente gera `.missing`. Distinguir `.permission`, `.missing`, `.ended` e `.failed`, inclusive quando a falha é passageira. O adaptador respeita a decisão de `accept` **antes de gravar cada bloco**, inclusive se o tamanho mudar. EOF confirmado é o único sucesso. Falta de espaço ao gravar vira `.noSpace`. O teto de 67.108.864 bytes não vale para o download principal. O adaptador interrompe leituras no cancelamento e remove parciais. `close` espera as tentativas terminarem antes de `clear()`. O retorno `true` de `clear()` significa falha na limpeza e ativa `cleanupWarning`. `false` significa sucesso.

O alvo [PreviewTransfers](../../ios/Packages/Transfers/Sources/PreviewTransfers) de Transfers implementa `PreviewDownloads`. A composição injeta a visita e o `stat` que segue links. MarkdownPreview agrupa as ocorrências. Cada nova leitura recebe uma URL inédita. Queda preserva as entregas, enquanto `clear()` aguarda a remoção e informa falha. A [matriz de Transfers](../Transfers/README.md) cobre erros, cancelamento e privacidade. Preview continua independente de Transfers e Editor.

## Verificação no aparelho

| Critério | Conferência |
| --- | --- |
| PV1 | Alternar, girar e redimensionar preserva o trecho, sem mover cursor ou abrir teclado. |
| PV2 | Só tabela larga e código rolam horizontalmente. Célula quebra sem reticências em iPhone e iPad. |
| PV3 | Texto de acessibilidade transforma linha em lista de cabeçalho e valor. |
| PV4 | VoiceOver lê cabeçalho e valor, rotor com nível, tarefa e texto juntos sem botão, alerta antes do conteúdo. |
| PV5 | Copiar com alvo de 44 pt permanece acessível, anuncia “Copiado” e permite rolar milhares de linhas. |
| PV6 | Imagem carregada acima mantém posição de leitura. |
| PV7 | Título e ícone distinguem alertas. Contraste de 4,5:1 em claro e escuro. |
| PV8 | Foco vai ao título da revisão e retorna ao link. |
| PV9 | Digitar com uma imagem indisponível na tela não gera anúncio do VoiceOver nem pisca o quadro. Reconectar mostra o carregamento. |

## Origem e reprodução

[MD4C](https://github.com/mity/md4c/tree/f9e5eb232b95b737373ae706648cb75bd259ed1a), MIT, apenas analisador e entidades. A licença acompanha os recursos da tela em `MD4C-LICENSE.txt`. [ORIGIN](../../ios/Packages/Preview/Sources/CMarkdown/ORIGIN) fixa o arquivo e cada fonte. Cada atualização da biblioteca exige reconferir o patch. O CI offline verifica o resultado e o original após reversão.

```sh
bash contracts/Preview/verify.sh
swift test --package-path ios/Packages/Preview -j 2 -Xswiftc -warnings-as-errors
python3 contracts/Preview/sanitize.py
bash contracts/Preview/upstream.sh "$diretorio_extraido_do_arquivo_verificado"
```

## Vetores compartilhados e diferenças

[21 entradas](vectors.tsv) alimentam tanto os testes Swift quanto [AndroidVectors.java](AndroidVectors.java). [A saída Android](android.tsv) registra os tipos de nó do `GFMFlavourDescriptor` do JetBrains Markdown 0.7.17, o mesmo do renderizador 0.46.0 com `lookupLinks = false`. A comparação é da árvore JVM e do mapeamento lido em `MarkdownPreview.kt`, `MarkdownExtension.kt` e `AnnotatedStringKtx.kt`. Não executamos Compose, TalkBack nem um navegador. Para refazer com JDK 21 e o cache do Gradle a partir da raiz:

```sh
cache=~/.gradle/caches/modules-2/files-2.1
md=$(echo "$cache"/org.jetbrains/markdown-jvm/0.7.17/*/*.jar)
kt=$(echo "$cache"/org.jetbrains.kotlin/kotlin-stdlib/2.5.0/*/*.jar)
echo "4c204c039fd0e883fd4509e78d0d5e77dee2b88792f9051075a7bf0b7ebc8e61  $md" | sha256sum -c -
echo "6163cdd7e635d01bf9f0329f9b4e7f67bb46454497c235e82d129fee470183a7  $kt" | sha256sum -c -
java -cp "$md:$kt" contracts/Preview/AndroidVectors.java contracts/Preview/vectors.tsv | diff -u contracts/Preview/android.tsv -
```

| Vetores | Comparação |
| --- | --- |
| heading, list, quote, alerts, unknown | Seis títulos, lista numerada, lista com caixas e item simples, citação, cinco alertas e desconhecido como citação. Em lista compacta o MD4C entrega texto diretamente no item. |
| table, htmlBreak | A árvore Android tem duas células na linha curta e três na longa. O documento Swift completa a curta e limita a longa a três. Ambos reconhecem a imagem e descartam a marca `<br>`. Em código dentro da célula, o MD4C conserva a contrabarra de `\|`, visível na prévia. |
| htmlBlock, htmlDetails, htmlUnclosed | Os dois reconhecem bloco HTML. Nada do interior é promovido a imagem ou link. |
| htmlComment, htmlImage, htmlAnchor, htmlInline | Marca ou comentário em linha some. Texto entre marcas continua. Entidades passam por uma única expansão. |
| style, htmlCode | Ênfase, negrito, tachado, código. No Android o analisador emitiu HTML_TAG dentro de CODE_SPAN e a leitura de `AnnotatedStringKtx.kt:305,377` indica que o renderizador esconde essa marca. No iOS o código a exibe literalmente, como já ocorre no bloco cercado. |
| code | No Android `MarkdownCode.kt` recorta a fonte e chama `replaceIndent()`. `MarkdownCodeTopBar.kt` copia o resultado sem outro tratamento. Isso pode suprimir indentação comum e normalizar quebras. No iOS a cópia remove só a última quebra do conteúdo do bloco, preservando tabulações, CRLF e linhas vazias internas. |
| written, reference, automatic, linked | Mesmos destinos revisáveis nos exemplos, relativo inativo, imagem com link conserva a ação. No Android a revisão mostra o endereço em LTR sem destaque do site nem teto explícito. No iOS controles, espaços especiais e marcas de direção são visíveis, há site e forma IDNA, e mais de 8.192 escalares desativa o link. Percentuais sobrevivem no endereço. |
| R14, nomes ambíguos | O Android substitui por U+FFFD os bytes percentuais que não formam UTF-8 e a entidade numérica de zero. O iOS recusa a imagem nesses casos e em escalares numéricos inválidos. U+FFFD escrito de propósito, inclusive em UTF-8 percentual válido, continua aceito. Em links comuns uma entidade de zero continua virando U+FFFD. |
| Carregamento | O Android pede todas as imagens no início e limita a fração a 100% se o tamanho crescer. O iOS aguarda a proximidade e retira o total ultrapassado durante a tentativa. O Android libera qualquer falha a cada novo pedido. Para as tentativas após edição, a diferença é que permissão negada, tipo recusado, excesso de tamanho e falta de espaço no aparelho não provocam nova consulta a cada tecla no iOS, e a imagem que não decodifica só refaz o `stat`. |

## Custo e limites

Por análise, 1.048.576 bytes de entrada, 64 níveis combinados de blocos e marcas, 600 mil eventos de entrada/texto e reservas de atributos, 8 MiB de texto e destinos contabilizados e cinco segundos de orçamento máximo. A tela pode reduzir o orçamento. Os pontos de interrupção ficam entre linhas e nos eventos síncronos. O limite de tempo é cooperativo e uma operação interna da biblioteca pode ultrapassá-lo antes do próximo evento. A recusa descarta todo o resultado. O documento anterior não recebe atualizações de uma geração expirada. A representação é uma lista de blocos com filhos limitados em profundidade, sem navegação recursiva de entrada arbitrária.

Medições da segunda rodada em Linux x86_64 com Swift 6.2.4, binário de testes debug, `/usr/bin/time -v` incluindo o executor.

| Grupo | Tempo total | Pico de RSS |
| --- | ---: | ---: |
| `fullMiB`, quatro textos de 1 MiB, parágrafo, código com 200 mil linhas, 100 mil links e tabela de 20 mil linhas | 2,98 s | 101.124 KiB |
| `emptyAndHostile`, excesso de entrada, 50 mil citações, 50 mil listas com linhas alternadas, excesso de eventos e caudas de autolinks | 1,92 s | 133.240 KiB |

Na terceira rodada, um endereço inativo com 1 MiB de U+0001 levou 0,98 s, contra 0,53 s com letras comuns, também em debug. Antes levava 5,4 s e era recusado por tempo. Não há teste de tempo para isso, porque o servidor é compartilhado.

A suíte do pacote inclui `ViewportTests` para retorno ao quadro, exclusão de caminhos do documento, cancelamento da espera, falta de espaço e cópia de NULs adjacentes. O script injeta 90 defeitos, incluindo as cinco mutações do primeiro parecer e as três proteções do parecer seguinte. O CI não roda este script. O script altera uma cópia temporária do MD4C para `referenceGap` e exercita publicação atrasada, cancelamento por edição, espera no fechamento e exclusão por caminho em `stalePublication`, `editCancelsRemovedPath`, `clearJoinsCancelledRead` e `otherPathsUseFreeSlots`. A origem fixada permanece intacta. Cada defeito reintroduzido fez falhar seu teste. Os tempos são por grupo. Não representam o aparelho. Para reproduzir, após `swift test`, rode `/usr/bin/time -v ios/Packages/Preview/.build/debug/PreviewPackageTests.xctest --testing-library swift-testing --filter fullMiB` e repita para `emptyAndHostile`. Para testar cada defeito em isolamento rode `python3 contracts/Preview/mutations.py`. Com `--scratch-path` personalizado, passe a mesma pasta como primeiro argumento do script.

## Revisão da origem

A consulta aos [avisos públicos do projeto](https://github.com/mity/md4c/security/advisories) devolveu zero entradas na verificação. A [comparação com v0.6.0](https://github.com/mity/md4c/compare/v0.6.0...f9e5eb232b95b737373ae706648cb75bd259ed1a) mostrou 46 commits posteriores. Os próprios [commits de listas implícitas](https://github.com/mity/md4c/commit/ff1cd9f95e) e [linhas alternadas](https://github.com/mity/md4c/commit/be8a0fec7e) citam GHSA-582f-rcwc-x4mp. Os vetores de regressão incluem ainda [pareamento em referências](https://github.com/mity/md4c/commit/e2c676604d) em `reference`, [tabulações](https://github.com/mity/md4c/commit/2671f25921) em `code` e [caudas de autolinks](https://github.com/mity/md4c/commit/f9e5eb232b) em `emptyAndHostile` e `sanitize.py`. Migrar para a próxima versão publicada que inclua os quatro consertos.

`upstream.sh` compila duas vezes o executável da origem, antes e depois do patch, sem habilitar os recursos exclusivos da prévia. Cada execução cobre 1.027 exemplos de especificações e regressões e 36 casos patológicos. `sanitize.py` compila a cópia usada no app com os recursos habilitados, AddressSanitizer e UndefinedBehaviorSanitizer, testa inclusive bytes inválidos, caracteres multibyte, CRLF, NUL, referências, tabelas e profundidade, e verifica os limites dos deslocamentos. Cada processo de entrada tem oito segundos para terminar.
