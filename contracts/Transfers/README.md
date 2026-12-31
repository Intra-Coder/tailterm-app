# Transferir durante uma visita

Fatia Linux de alto risco. [Transfers](../../ios/Packages/Transfers) consome a intenção de [FileBrowser](../FileBrowser) e caminhos em bytes de [FileListing](../FileListing). Não abre conexões, não resolve links e não registra nomes, caminhos, dados ou mensagens livres de erro.

## Entrada da tela iOS

Na partida, o app inicia `TransferStorage.shared` sem aguardar a limpeza para exibir a primeira janela. A preparação do cache em Caches roda fora da tela. A composição monta `TransferCleanupBanner` uma vez na superfície da janela, aguarda `storage.cache` e cria um `Transfers` e um `TransferPresentation` por visita. O adaptador solicita proteção completa e verifica a exclusão de backup no diretório e em cada parcial antes da gravação. Em aparelho, verifica também a classe de proteção. No simulador, o teste associa o pedido ao inode publicado.

`TransferPanel` recebe a apresentação, o nome da Máquina, as ações da visita e a vista da pasta. No iPhone, ocupa o conteúdo da janela. No iPad, ocupa o painel de Arquivos e deixa o painel da Sessão visível. O dono da pasta entrega a intenção resolvida por `FileBrowser` a `presentation.open(intent)` e continua a tratar texto e navegação. Devolve o foco à última linha em `returnedToFolder`. O Voltar externo consulta `presentation.back()` e consome o gesto se retornar verdadeiro. As ações de Aprovação, VPN, impressão divergente e causa de fim vêm da visita. A tela permanece montada durante o redimensionamento.

Para SFTP, criar um `SFTPTransferLink` por visita e passar `link.adapter.source` ao ator. Depois de obter `FileChannels` da visita, chamar `link.replace(with:endingPrevious:for:recordEnd:)`. O parâmetro `endingPrevious` carrega a causa original quando a composição troca um enlace antes do observador. O observador e a substituição retiram o enlace antigo da origem, registram a causa e entregam `.ended` antes de publicar o novo. `recordEnd` guarda os dados de apresentação antes do evento. Chamadas simultâneas com os mesmos canais compartilham a decisão. Quando ao menos uma chamada ativa instala o enlace, todas recebem verdadeiro e a composição o mantém aberto. Um retorno falso autoriza liberar os canais rejeitados, que ficam excluídos de novas instalações. A composição invalida o slot ao sair e envia `.close`. O reenlace continua a cargo da visita.

O visor confere as dimensões do cabeçalho IHDR do PNG antes de entregar os dados ao Image I/O. Depois inspeciona os metadados do decodificador antes de abrir o quadro. O limite é de 128 MiB no arquivo, 16.384 pixels por lado e 64 milhões de pixels por quadro. GIF solicita um quadro por vez até 1.024 quadros. Acima desse número, mostra o primeiro quadro parado. Os quadros completos abrem mesmo sem o marcador final ou com bytes depois dele. A miniatura considera a orientação EXIF, a área visível, a escala da tela e o zoom de até 5×. O teto de 4.096 pixels por lado e 8.388.608 pixels já conta o lado menor arredondado para cima. Imagem sem quadro utilizável ou fora dos limites de tamanho segue `.unavailable(opening)` e mostra “Imagem indisponível”.

O exemplo `-sample-transfers` usa o navegador, o cache e a máquina de estados reais com uma origem controlada por ações de teste. Os testes de exemplo aparecem apenas no esquema Debug de testes.

## Composição

Em tarefas Swift, usar `await TransferCache(in:privacy:)` e `await cache.retryCleanup()`. As entradas síncronas ficam para chamadas fora das tarefas e da thread da tela. A inicialização continua aguardando a limpeza. Cada parcial e cada leitor de PDF tem sua própria `DiskQueue`. O cancelamento pode aparecer enquanto uma gravação está parada. A volta à pasta espera o descarte do parcial. Se uma cópia para compartilhar estiver lendo o PDF, Voltar pode retornar antes de a leitura terminar. O leitor fecha o descritor na própria fila depois da leitura. Durante uma limpeza, `cleanupWarning` devolve o último resultado publicado sem aguardar o disco. Ao retornar da limpeza, o aviso já reflete o resultado.

1. Na abertura do app, fora da thread da tela, criar **um** `TransferCache(in:privacy:)` no diretório privado de caches existente. Compartilhá-lo entre visitas. A inicialização só retorna depois da limpeza de `remote-files`, inclusive cópias de entregas antigas. Não recriar o cache ao girar, reabrir a lista ou criar outra janela. A raiz é fornecida pelo app e deve ser estável. A limpeza usa descritores, remove links sem segui-los e recusa um link na própria raiz. O app observa `cleanupChanges` e consulta `cleanupWarning`. Uma falha ao apagar não impede novos downloads. Nunca usar uma raiz insegura ou sem proteção.
2. Criar um ator `Transfers` por visita. Observar `states()`, que começa no estado atual e só guarda a última atualização para cada assinante. Usar `attempt` e `phase` para anúncios. Consultar `state` também na montagem. `source` recebe o **destino físico em bytes**, nunca o texto mostrado. A cada tentativa, criar um leitor preguiçoso a partir do enlace **atual**. Sem enlace, a primeira leitura falha imediatamente com `.ended(.dropped)`, sem discar ou aguardar reconexão. Cada leitura retorna um bloco não vazio em ordem ou `.end` confirmado, ou lança `FileError`. O primeiro pedido pode abrir o canal. `close()` interrompe a alça disponível e libera a espera ao fechar ou ao atingir o prazo do adaptador. No SFTP, se a abertura ainda estiver em curso, o adaptador fecha a alça tardia sem pedir outro bloco. A leitura principal seguinte e a vaga de prévia podem aguardar até o prazo, independente da limpeza local. A janela e a confirmação de fim pertencem ao transporte.
3. Enviar `.open(intent)` para imagem ou PDF. Texto vai ao Editor. A tela de Arquivos mostra o aviso de tipo não suportado. O estado mantém o nome da entrada tocada, recebido e total. Para cada evento, aguardar seu retorno para considerar a limpeza concluída. Aceitar novos eventos enquanto outro aguarda. Se `handlesBack`, Cancelar, Voltar e fechar o visualizador enviam `.dismiss` e consomem o gesto. Não enviar o mesmo Voltar à pasta. Sair da visita envia `.close`. Encaminhar o fim do enlace ativo por `.ended`, inclusive durante uma leitura suspensa. Informar o `.ended` do enlace antigo **antes** de disponibilizar o novo. Não reenviar fins de enlaces antigos. Cancelar e trocar de arquivo registram a escolha ao chegar, mesmo enquanto a tentativa anterior encerra. Uma queda nessa janela preserva o cancelamento, a saída ou a falha do novo arquivo. Se a falha já estava visível, manter a causa e a opção de repetição originais. A repetição ainda consulta o enlace.
4. `.retry` recomeça no byte zero do mesmo destino. Após queda, a repetição pede à composição um `reconnect` idempotente. Se FileBrowser já reconectou, devolver sucesso sem discar novamente. Caso contrário, a composição informa `.approval`, `.vpn` ou `nil` e só devolve sucesso com o novo enlace disponível. Ao cancelar, sinalizar a tarefa de reconexão imediatamente. A tela volta assim que conclui a limpeza local. A composição descarta e libera qualquer enlace devolvido após o cancelamento. A composição não muda a pasta. Divergência de identidade na reconexão, na origem principal, em prévia ou no observador bloqueia a visita mesmo depois de cancelar ou trocar o pedido. Só essa falha atravessa tentativas. Chamar `identityChanged` uma vez para encerrar o enlace e o navegador, sem rediscagem. Após `.close`, manter a visita fechada, sem callback. A composição mostra a impressão recebida de Access.
5. O estado de visualização persiste. Consumir `takeOpening()` uma vez para o visualizador interno. A URL é privada. Se o visualizador não estiver disponível, enviar `.unavailable(opening)` para apagar o arquivo e oferecer repetição. Só a ação Compartilhar do PDF pede `sharePDF(opening)` com a abertura que a originou. `PDFShareFailure` separa cancelamento, ação indisponível e erro ao preparar a cópia. Sair ou trocar de arquivo invalida essa autorização imediatamente. Entregar ao sistema apenas o arquivo de `PDFDelivery`, com tipo `application/pdf`, nome sugerido saneado e leitura apenas. Nunca conceder a pasta ou a URL do visualizador. O nome sugerido é metadado. A cópia tem outro UUID e sobrevive ao fechamento do visualizador. Ao terminar ou cancelar a folha, chamar `finish(delivery)`, inclusive se a apresentação falhar. Se o processo morrer, vale a limpeza da próxima abertura.
6. Passar a `preview(_:)` somente destinos já resolvidos na mesma Máquina. Validar referências externas, ambíguas e codificadas em Preview, antes da resolução. Cada leitura aceita até 64 MiB somando todos os blocos, qualquer que seja o tamanho anunciado. Até quatro leituras simultâneas compartilham as vagas. O principal é independente. Chamadas para o mesmo destino compartilham a tarefa e a URL no documento. Ao fechar ou trocar de documento, aguardar `cancelPreviews()` e descartar as URLs emprestadas.

   Uma queda interrompe os pedidos pendentes. As URLs **já entregues** continuam legíveis no documento, inclusive após reconexão. Repetir um destino sem entrega consulta a origem atual, mesmo com PDF aberto. Sem enlace, a chamada falha com `.dropped` e permite outra tentativa. A prévia nunca disca nem envia `.ended` por queda de uma leitura individual. A composição informa o fim do enlace conforme o item 3.

   Cada lote preserva o motivo que interrompeu suas chamadas. Um pedido novo durante a limpeza aguarda o lote anterior. Se um segundo evento o interromper, recebe o motivo desse segundo evento. Uma URL entregue já encerrou a chamada com sucesso, portanto nunca recebe um erro retroativo. A coluna final indica o destino da cópia.

   | Motivo | Na fila | Lendo | Esperando limpeza | Já entregue |
   | --- | --- | --- | --- | --- |
   | Queda do enlace | `.dropped` (M) | `.dropped` (M, P) | `.dropped` (L) | Mantém a URL (M, L, R, P) |
   | Troca ou fechamento do documento | `.cancelled` (M) | `.cancelled` (M) | `.cancelled` (L) | Apaga (M, L) |
   | `cancelPreviews()` | `.cancelled` (M, V) | `.cancelled` (M) | `.cancelled` (L) | Apaga (M, L) |
   | `.close` da visita | `.cancelled` (M) | `.cancelled` (M, C) | `.cancelled` (L) | Apaga (M, L, R) |
   | Identidade divergente | `.identityMismatch` (M) | `.identityMismatch` (M, I) | `.identityMismatch` (L) | Apaga (M, L) |
   | Espera de VPN no principal | Continua na fila (F) | Continua lendo (F) | Continua esperando (F) | Mantém a URL (F) |
   | Erro do próprio arquivo | Impossível antes de obter vaga | Erro tipado da origem ou do cache (F, T) | Impossível antes de abrir o arquivo | Impossível, a chamada terminou. Erro de outro arquivo mantém a URL (F) |

   VPN é um aviso de espera da reconexão. Se a perda de VPN encerrar o enlace com `.dropped`, aplica-se a linha de queda. Um erro de arquivo como `.missing`, `.permission`, `.download`, `.noSpace` ou `.tooLarge` afeta só aquele destino. Uma divergência detectada pela origem também encerra a visita, salvo se a visita já foi fechada.

   Provas Linux em [PreviewEnd.swift](../../ios/Packages/Transfers/Tests/TransfersTests/PreviewEnd.swift) e [Reconnection.swift](../../ios/Packages/Transfers/Tests/TransfersTests/Reconnection.swift). Em `cancelBatch`, **M** é `previewEndMatrix` (quatro leituras, duas na fila e uma entrega, com queda nas duas ordens), **L** é `previewAcrossCleanup`, **V** é `grantAcrossBatches`, **P** é `previewMainDrop`, **C** é `previewIdentityAfterClose` e **F** é `vpnAndFileErrors`. Em `previewPool`, **R** é `previewAfterBrowserReconnect`. Em `mismatchEndsVisit`, **I** é `previewEndsVisit`. **T** é `previewLimit`.

### Imagens de Markdown

Usar o produto `PreviewTransfers` deste pacote. O alvo separado depende de Preview e Transfers e acessa a tentativa por bloco com visibilidade de pacote. O núcleo de Transfers continua sem importar o analisador de Markdown. Mínimo macOS 15.4 para o fechamento isolado do leitor de PDF.

Criar `PreviewTransfers(visit:stat:)` para o documento ativo da visita. A composição fornece o `stat` cancelável do enlace atual, seguindo links na mesma Máquina e devolvendo a `Entry` resolvida com nome, tipo, tamanho e data. Erros de `stat` seguem como `FileError`. Identidade divergente encerra a visita também nessa etapa. O pedido de bytes recebe o caminho da referência validada por Preview. Com SFTPTransfers, usar a associação ao destino físico conferido pelo stat, conforme a seção de SFTP. A interface de Preview não devolve um caminho físico junto com a entrada.

Só a entrada antiga `preview(_:)` reutiliza por caminho. MarkdownPreview já agrupa ocorrências e decide quando repetir. Cada chamada do adaptador cria outra cópia, mesmo com tamanho e data iguais. Até limpar, todas as URLs entregues são imutáveis e sobrevivem à queda. Um novo pedido requer que Preview efetivamente solicite a leitura. A reconexão sozinha mantém as imagens prontas.

Antes de cada gravação, `accept` recebe os bytes **daquele bloco**. O total acumulado não pode superar o menor entre o limite solicitado e 64 MiB. Recusa ou cancelamento descarta o parcial, interrompe só essa tentativa e mantém a vaga até terminar a leitura e o fechamento. A fila é comum ao item 6. A composição aguarda `close()` de MarkdownPreview antes de trocar o documento. `clear()` interrompe o lote e aguarda a limpeza local, inclusive das entregas anteriores à queda. Devolve verdadeiro se houve falha ao remover uma cópia ou parcial da prévia. Uma queda não consome o relatório de remoção do parcial (`cleanupAcrossDrop`). O aviso global do cache pode continuar ativo por outros arquivos. Principal e entrega do PDF têm vidas independentes.

| TransferFailure na leitura | ImageFailure | Prova Linux |
| --- | --- | --- |
| `.missing` | `.missing` | `imageFailures` |
| `.permission` | `.refused` | `imageFailures` |
| `.dropped` | `.dropped` | `imageFailures`, `markdownVisit` |
| `.identityMismatch` | `.dropped` após encerrar a visita, como em stat | `imageFailures` |
| `.noSpace` | `.noSpace` | `imageFailures` |
| `.tooLarge` | `.tooLarge` | `blockAdmission` |
| `.cancelled`, inclusive recusa do bloco | `.dropped` | `interruptOne`, `blockAdmission` |
| `.visit` | `.dropped` | `imageFailures` |
| `.download` ou `.cannotOpen` (só visualizador) | `.failed` | `imageFailures` para erro de leitura |

`freshCopies` verifica bytes, URLs, falha ao apagar e isolamento do PDF. `markdownVisit` usa a sessão real, quatro leituras, fila, edição, queda e reconexão. `warningAfterDownloadPreparesCache` verifica o aviso após repetir o preparo durante um download. `closeBeforeFirstPDFRead` identifica a fila de fechamento no Linux.

O adaptador obrigatório `FilePrivacy` aplica proteção completa e exclusão de backup à pasta e ao parcial antes do primeiro byte. Falha impede publicação. No Linux, o duplo observa as chamadas. O app precisa conferir os atributos no aparelho. A gravação usa pasta 0700, arquivo exclusivo 0600, UUID.part, sincronização e renomeação na mesma pasta para UUID com sufixo permitido. O original nunca compõe o caminho local.

## SFTP na visita autenticada

O produto [SFTPTransfers](../../ios/Packages/Transfers/Sources/SFTPTransfers) fica em alvo próprio para compartilhar a entrada de prévia com visibilidade de pacote e manter Access fora do núcleo. Criar `SFTPTransfers(current:)` com uma consulta síncrona curta ao enlace atual. Passar `adapter.source` ao inicializador de Transfers e `adapter.previews(for: visit)` ao documento. A composição observa `SFTPTransfers.end(of:)` e encaminha a causa por `.ended` antes de trocar o enlace. Observador cancelado recebe nil. Fechamento local corresponde a `.cancelled`. Só a composição fecha a visita.

A origem captura os canais de cada tentativa e abre o destino físico na primeira leitura. Somente `last` confirma o fim. Os bytes desse bloco vêm antes de `.end`. Um bloco vazio sem confirmação falha. O fechamento sinaliza a alça disponível em fila própria e aguarda o retorno da operação. Durante a abertura ainda não existe alça individual. Access abandona a resposta se a tarefa for cancelada e não oferece interrupção individual da abertura com espera pelo transporte. Por isso a origem espera a resposta, fecha a alça tardia e não pede bytes. O prazo de fechamento é de cinco segundos, medido pelo relógio monotônico a partir do início do descarte. Uma abertura, leitura ou fechamento retido deixa de ocupar a vaga ao expirar. A operação tardia ainda libera sua alça. A API confirma somente o fechamento local.

MarkdownPreview agrupa a demanda por caminho. Usar um adaptador por documento e uma sequência de stat e prévia por referência de cada vez. O stat resolve uma vez, consulta atributos sem seguir outro link, devolve a entrada com o tipo real e só guarda o destino em bytes e a origem daquele enlace para arquivos. Preview recusa a pasta, inclusive via link, sem repetir a consulta a cada edição (`folderImages`). A leitura consome essa associação uma vez. O início de cada stat invalida a associação anterior, inclusive se o resultado for pasta, erro ou cancelamento (`invalidatedStat`). O método `clear` descarta as pendentes. Para FIFO, soquete ou dispositivo, Access informa `.other`. O stat devolve `nil` e Preview recusa o tipo sem ler bytes nem repetir a consulta a cada edição (`specialImages`). Se mudar o enlace, repetir desde o stat. O servidor ainda pode substituir o próprio destino físico entre as chamadas. SFTP não oferece aqui uma operação atômica de conferência e abertura.

### Erros de canal

Se apenas o SFTP cair durante uma visita aberta, a operação informa queda. Assim que a queda é informada, com a falha já visível e antes de a pessoa repetir, a composição fecha esse enlace, mesmo que o SSH ainda responda, e encaminha o fim por `.ended` nesse momento. O fechamento local preserva a falha e a opção de repetir. `reconnect` nunca encaminha o fim de um enlace que ele mesmo fechou (`retryAfterSFTPDrop`). Se a Máquina nunca ofereceu SFTP, a abertura da visita mantém `.sftpUnavailable`, sem repetição (`visitReasonAndRetry`). A tabela vale para operações nos canais já abertos.

Cada linha é um caso de `channelErrors` em [SFTPTests.swift](../../ios/Packages/Transfers/Tests/TransfersTests/SFTPTests.swift). A coluna de entrada usa `.access` para envolver AccessError. Falha de canal isolado e uso incompatível falham só o pedido. Se forem comunicados como fim do enlace pelo observador, o motivo é `.refused`. A identidade prevalece inclusive sobre cancelamento. Na fronteira de Markdown, ImageFailure só oferece `.dropped` para esse caso. A visita já foi bloqueada por identidade antes de devolver esse erro.

| FileChannelError | FileError |
| --- | --- |
| `.missing` | `.missing` |
| `.permission` | `.permission` |
| `.notFile` | `.failed` |
| `.tooManyLinks` | `.failed` |
| `.failed` | `.failed` |
| `.access(.channelEnded)` | `.failed` |
| `.access(.wrongPurpose)` | `.failed` |
| `.access(.outsideTailnet)` | `.ended(.unreachable)` |
| `.access(.vpnOff)` | `.ended(.unreachable)` |
| `.access(.unreachable)` | `.ended(.unreachable)` |
| `.access(.hostKeyMismatch(_))` | `.ended(.identityMismatch)` |
| `.access(.identityReplaced)` | `.ended(.identityMismatch)` |
| `.access(.trust(.mismatch(chave)))` | `.ended(.identityMismatch)` |
| `.access(.trust(demais))` | `.ended(.refused)` |
| `.access(.declined)` | `.ended(.cancelled)` |
| `.access(.unanswered)` | `.ended(.refused)` |
| `.access(.identityRequired(_))` | `.ended(.refused)` |
| `.access(.loginRefused)` | `.ended(.refused)` |
| `.access(.policyDenied)` | `.ended(.refused)` |
| `.access(.unknownLoginUser)` | `.ended(.refused)` |
| `.access(.channelRefused)` | `.ended(.refused)` |
| `.access(.trust(.cancelled))` | `.ended(.cancelled)` |
| `.access(.trustWithdrawn)` | `.ended(.cancelled)` |
| `.access(.machineRemoved)` | `.ended(.cancelled)` |
| `.access(.cancelled)` | `.ended(.cancelled)` |
| `.access(.approvalDenied)` | `.ended(.approvalDenied)` |
| `.access(.approvalExpired)` | `.ended(.approvalExpired)` |
| `.access(.dropped)` | `.ended(.dropped)` |
| `.access(.sftpUnavailable)` | `.ended(.dropped)` |

`confirmedPieces` verifica blocos, fim confirmado e fechamento em fila própria. `interruptSFTP` retém a abertura e a leitura e verifica o descarte tardio. `pinnedStat` troca o link e o enlace. `sftpVisit` usa AccessTesting, com arquivo vazio, crescimento, encolhimento, fila, queda, repetição e troca de chave. `noPrivateOutput` inclui a origem SFTP no processo filho. `renamedPreview` interrompe a publicação após renomear. A retirada do lote conserva a causa e apaga a cópia sem entrega. O cancelamento individual aguarda a remoção e uma limpeza concorrente participa dessa espera.

## Texto e apresentação

A composição distingue remoção e substituição confirmada pela causa original de Access antes de convertê-la em `VisitEnd`. Nesses casos, mostrar a mensagem da visita sem prefixo de arquivo.

Referências Android em [DownloadProgress.kt](../../app/src/main/kotlin/tech/intrador/tailterm/files/DownloadProgress.kt), [RemoteFilesErrorText.kt](../../app/src/main/kotlin/tech/intrador/tailterm/files/RemoteFilesErrorText.kt), [PdfOpener.kt](../../app/src/main/kotlin/tech/intrador/tailterm/files/PdfOpener.kt) e [strings.xml](../../app/src/main/res/values/strings.xml). A tela localiza cada estado e usa `ReadableSize` em B, KiB ou MiB. Em falha, prefixar com “{nome}: ”. Usar `viewer` para escolher a mensagem mesmo se o nome for um link sem extensão.

| Estado | Texto e ação |
| --- | --- |
| Inativo ou fechado | Navegador ou saída da visita, sem superfície de download |
| `.waitingForPrevious` | Manter o quadro anterior, com “Cancelar” disponível. Após 1 s nesta fase, mostrar e anunciar “Aguardando {máquina} encerrar o download anterior…”. Ignorar outro toque no mesmo arquivo. Cancelar volta à pasta sem esperar a abertura anterior. Quando a alça anterior fecha, seguir para reconexão ou download, mesmo com zero bytes (`waitingForPreviousDownload`). |
| Baixando | “Baixando…”, nome, “{recebido} de {total}” e barra determinada. Com total nulo, só recebido e barra indeterminada. Um único “Cancelar”. Ao igualar o total, a barra cheia ainda indica download. Ao ultrapassá-lo, o total some até a próxima tentativa. Se terminar menor, ajustar o total conhecido ao recebido. |
| Cancelando | Manter o quadro com Cancelar indisponível. Após 1 s mostrar “Cancelando…”. Na troca, o estado já identifica o novo pedido. Manter o nome anterior no quadro de cancelamento ou omitir o nome se não houver quadro anterior. Ao desistir, voltar à pasta assim que o parcial sair. |
| Reconexão | “Conectando a {máquina}…” e “Cancelar” |
| Aprovação | Painel de Aprovação de Arquivos, “Abrir” e “Cancelar”. A página e o prazo ficam em Access. |
| VPN | “A VPN do Tailscale está desligada.”, “Ligar”, “Aguardando a conexão do Tailscale…” e “Cancelar” |
| Sumiu | “Este arquivo não existe mais.” |
| Permissão | “O usuário de login não tem permissão para ler este arquivo.” |
| Queda | “A conexão caiu durante o download. Reconecte e tente de novo.” |
| Falha | “Não foi possível baixar a imagem.” ou “Não foi possível baixar o PDF.” |
| Sem espaço | “Falta espaço neste aparelho. Libere espaço e tente de novo.” |
| Baixou, mas não abre | “Imagem indisponível” ou “Não foi possível abrir este arquivo.” |
| Reconexão recusada | A visita informa o motivo de Access, incluindo Aprovação negada ou expirada, Máquina inacessível e falta de SFTP. |
| Falha na entrega | “Não foi possível preparar o PDF para compartilhar.”, “Tentar de novo” e “Fechar”. Manter o PDF aberto. |
| Erro recuperável | “Tentar de novo” e “Fechar” |
| Máquina removida | “Esta máquina foi removida do Tailterm.” A tela ignora `canRetry` e mostra só “Fechar”. |
| Substituição de identidade confirmada pela pessoa | “A identidade desta máquina foi substituída. Abra os arquivos de novo.” Só “Fechar”. |
| Identidade trocada | “a chave da máquina não confere com a esperada e a conexão foi recusada.” Folha de identidade da seção 11.3, só “Fechar”. |
| Aviso de limpeza | “Uma cópia temporária ficou neste aparelho” / “O Tailterm vai tentar apagá-la de novo.” / “Apagar agora” e “Fechar”. A faixa pertence ao app. “Apagar agora” chama `retryCleanup()` fora da thread da tela. |
| Imagem | Nome e Voltar, fundo preto. Apagar ao fechar. |
| PDF | Nome e “Compartilhar”. Avisar “O aplicativo de destino pode manter uma cópia.” No iOS o PDF abre internamente. O Android usa “Abrir com” e, sem leitor, “Nenhum aplicativo instalado consegue abrir PDF. Instale um leitor de PDF e tente de novo.” e “OK”. |
| Tipo sem visualizador | “Tipo não suportado”, nome, “Tamanho: {tamanho}” quando conhecido, “O Tailterm abre textos (.md, .txt), imagens (.png, .jpg, .jpeg, .gif, .webp) e PDF.” e “OK” |

## Design da seção 17

| Regra | Decisão e prova Linux |
| --- | --- |
| TR1 | Zero, ausente e extrapolado ficam desconhecidos. O Android limita a barra mas pode exibir “12 de 10”. Aqui `latestOnly` não permite esse texto. |
| TR2 | Chegar ao total não confirma o fim. `unknownAndShrinking`, `progressAndConfirmedEnd`. |
| TR3 | O último estado substitui progresso pendente. Um bloco não altera a tentativa ou a fase. `latestOnly`. |
| TR4 | Cancelar mantém a fase até limpar e consome novas solicitações. `waitsAndBack`, `lastBlock`. |
| TR5 | O parcial já foi descartado quando a pasta volta. O próximo nome aparece enquanto a leitura aguarda o fechamento ou o prazo SFTP e ainda aceita Cancelar. `stuckCloseAndSameTap`, `replaceAndCancel`. Uma prévia em fechamento mantém sua vaga até fechar ou expirar o prazo SFTP. `cannotShareWhileLeaving`. |
| TR6 | Ao repetir, o novo estado separa reconexão, Aprovação e VPN. O Android mostra “Baixando…” com zero. `waitsAndBack`. |
| TR7 | `handlesBack` cobre visualizador, falha, preparação, espera e download, antes da navegação. `openSurvivesDrop`, `visitReasonAndRetry`, `stuckCloseAndSameTap`. |
| TR8 | Outro toque no mesmo destino durante a leitura não recomeça. `sameTap`. |
| TR9 | `canRetry` distingue falhas recuperáveis de fim por divergência ou ausência de SFTP. Divergência tardia também encerra a visita, salvo após saída. `visitReasonAndRetry`, `mismatchEndsVisit`. |
| TR10 | `.failed(.visit(reason))` preserva a causa da tentativa de reconexão. Repetir usa o destino da última escolha e reaproveita o enlace do navegador. `visitReasonAndRetry`, `lastBlock`, `errorsAndRetry`. |
| TR11 | Falha local genérica ou de abertura permite repetir. `failClosed`, `unavailableAndStaleViewer`. |
| TR12 | `TransferFailure.message(for:)` distingue espaço, tipo e erro. Prefixo e causas da visita ficam na apresentação. `visitReasonAndRetry`. |
| TR13 | `.ready` permite consumir a abertura. Em `.viewing`, `opened` preserva o arquivo no redimensionamento. `latestOnly`, `viewers`. |
| TR14 | Queda mantém o visualizador e permite novas prévias após reconexão. `previewPool`, `cancelBatch`. Identidade trocada, saída e troca apagam a cópia interna. `openSurvivesDrop`, `selectiveDelivery`, `unavailableAndStaleViewer`. |
| TR15 | `sharing` indica preparação e entrega. Reter o ator até o retorno da folha. A entrega em curso sobrevive a fechar o PDF ou a visita. `selectiveDelivery`, `cannotShareWhileLeaving`. |
| TR16 | A falha de compartilhar conserva o PDF e admite outro pedido. `retrySharingLink`. |
| TR17 | Um link “atual” leva ao PDF por `FileIntent.action`. O nome sugerido é “atual.pdf”. `retrySharingLink`. |
| TR18 | Uma só faixa por app. Repetir a limpeza não remove arquivos em uso. Quando a pasta volta a estar disponível, a próxima tentativa verifica de novo as proteções. `appCleanup`, `cleanOnlyOwnedDirectory`. |
| TR19 | Somente `viewImage` e `openPDF` iniciam leitura. `rejectOtherActions`. |

### Aceitação no aparelho

- TV1. iPhone em tela cheia, iPad no painel de Arquivos com terminal visível. Folha no iPhone, âncora no botão do iPad, inclusive em janela estreita ou após giro.
- TV2. Imagem sobre preto com pinça, toque duplo, GIF animado e contraste medido. Girar e redimensionar sem fechar, reabrir ou baixar de novo.
- TV3. VoiceOver anuncia uma vez início com nome, espera, falha com causa, cancelamento concluído e aviso de limpeza. No foco, a barra informa o valor ou os bytes recebidos se desconhecido.
- TV4. Foco no título ao abrir e na linha original ao fechar. O gesto de sair equivale a Voltar.
- TV5. Truncar no meio preservando extensão, nome inteiro no VoiceOver e Cancelar visível com texto grande.
- TV6. Com Reduzir Movimento, manter a barra indeterminada parada.
- Prazo SFTP. A abertura ou o fechamento retidos liberam a próxima tentativa e a vaga de prévia em até cinco segundos. Os testes usam um prazo controlado e verificam a liberação sem depender do relógio.

## Mapa de aceitação

[Testes Linux](../../ios/Packages/Transfers/Tests/TransfersTests). A coluna final é pendência de integração e dispositivo.

| ID | Prova Linux | Mac e aparelho |
| --- | --- | --- |
| P-135 | `progressAndConfirmedEnd`, `unknownAndShrinking` exercitam blocos curtos e fim explícito | SFTP no aparelho, 32 KiB, janela 1–16, lentidão e velocidade real |
| P-136 · R14, T24 | `privatePublication`, `failClosed`, `cleanOnlyOwnedDirectory`, `killedProcess`, `previewLimit`, `previewPool`, `cancelBatch` | Conferir proteção e exclusão de backup reais, reiniciar app e conferir cache. Preview valida referências. |
| P-137 | `replaceAndCancel`, `progressAndConfirmedEnd`, `unknownAndShrinking` | Barra, nome, tamanhos e VoiceOver |
| P-138 · T24 | `lastBlock`, `replaceAndCancel`, `killedProcess` com SIGKILL após criação, escrita, sincronização e troca | Gesto Voltar, interrupção de canal real e fechamento de janela |
| P-139 · T10 | `errorsAndRetry`, `mismatchEndsVisit`, `failClosed`, `lastBlock` | Renegociação SSH, impressão e encerramento de todos os canais, disco cheio |
| P-140 | `waitsAndBack` | Aprovação e VPN reais, retorno do navegador sem perder a pasta |
| P-141 | `viewers` | PNG, JPG/JPEG, GIF animado, WebP, zoom, pinça e deslocamento |
| P-142 · R14 | `selectiveDelivery`, `cannotShareWhileLeaving`, `unavailableAndStaleViewer` | Abrir PDF internamente e conferir destinatário, nome, concessão e âncora no iPad |
| P-143 | `unavailableAndStaleViewer`, `viewers`, `selectiveDelivery`, `progressAndConfirmedEnd` | Redesenho e falha do visualizador com Tentar de novo ou Fechar |

`noPrivateOutput` executa em processo filho uma transferência com erro e procura marcadores sintéticos de nome, pasta e conteúdo em stdout e stderr. Conferir também os logs dos adaptadores na integração.

## Regressão

Executar no Linux, com Swift 6.2.4 e uma pasta de trabalho gravável.

```sh
swift test --package-path ios/Packages/Transfers --scratch-path "$TMPDIR/build" -j 2 -Xswiftc -warnings-as-errors
# A mutação 0644 precisa que a máscara preserve a leitura de grupo e outros.
(umask 0022 && python3 contracts/Transfers/mutations.py "$TMPDIR/build")
python3 ios/Packages/Transfers/Tests/review_mutations.py "$TMPDIR/build"
```

`aSlowDiskLeavesOtherTransfersAndCancelRunning` retém uma gravação por núcleo, observa Cancelar e confere os bytes de outra transferência no mesmo cache antes de soltar as gravações. Uma mutação remove o executor do parcial para reproduzir o bloqueio.

Mais oito mutações cobrem o disco. `backDuringPDFRead` retém a leitura até Voltar retornar e `closeBeforeFirstPDFRead` recusa a proteção da cópia antes da primeira leitura. `warningDuringCleanup` consulta o aviso durante e depois de uma nova tentativa. `removalOutsideTask` e `maintenanceOutsideTask` verificam a ausência de tarefa Swift durante a remoção, o preparo e a nova limpeza, com uma mutação por operação. `independentPDFReaders` exige que as leituras avancem em filas independentes. `sweepDuringCreation` força uma varredura completa logo após criar o parcial e confere os bytes publicados.

Seis mutações verificam o tratamento de tipos especiais como erro, pasta ou arquivo, a conservação indevida da associação anterior, o segundo toque durante a espera e a perda da falha visível no fechamento local.

Dez mutações adicionais cobrem a recusa de pasta e a ausência de associação (`folderImages`), queda e cancelamento (`channelErrors`), bloco vazio sem fim (`emptyIntermediatePiece`), aviso de remoção (`cancelledCopyWarning`), consumo único e limpeza das associações (`pinnedStat`) e entrada e saída da espera (`waitingForPreviousDownload`).

O script do contrato inclui 39 mutações de SFTP e publicação. Elas alteram o fim confirmado, a espera pelo transporte, o fechamento e a fila, a associação ao stat, os metadados, as causas de erro, a reflexão, os logs e o descarte após renomear. A retirada do registro de remoção individual deixa o pedido seguinte avançar enquanto a limpeza está suspensa. Executar os testes também com `taskset -c` em um e dois núcleos disponíveis.

As 37 mutações originais e as 19 da primeira revisão permanecem. A segunda revisão acrescenta 15, entre elas os quatro defeitos plantados do parecer. `previewEndMatrix` detecta a fila sem despertar, `grantAcrossBatches` verifica a devolução da vaga e `staleMainResults` em `mismatchEndsVisit` detecta tanto o arquivo pronto abandonado como a divergência tratada após fechar. `visitReasonAndRetry` preserva a falha exibida quando o enlace cai depois.

Cada script executa o controle verde, recompila um arquivo por defeito em cópias temporárias independentes e exige falha do teste correspondente. Reutiliza os objetos dos testes e termina com o controle verde. Erro de compilação ou timeout não conta como detecção.

Em revisão anterior, com a saída da visita bloqueada no fechamento de uma prévia, a ação Compartilhar ainda criava uma entrega que sobrava na pasta. A prova reproduziu as duas falhas. A visita agora invalida o visualizador antes de aguardar a limpeza. O teste `cannotShareWhileLeaving` exige cancelamento e pasta vazia.

O caso de encolhimento até zero em `unknownAndShrinking` detectou um total zero persistente. O total agora fica desconhecido também no estado pronto. Em `cannotShareWhileLeaving`, a saída só terminava depois do fechamento da origem auxiliar. Agora ela aguarda a limpeza local e a vaga fica reservada até fechar o canal. Em `cleanOnlyOwnedDirectory`, uma pasta insegura que voltava a ficar disponível ainda bloqueava a repetição. `retryCleanup()` refaz a abertura segura e preserva os arquivos vivos.

## Regressões do parecer de revisão anterior

As sondas reproduziram a prévia recusada, a queda que restaurava a escolha anterior e a divergência descartada depois de cancelar. [Reconnection.swift](../../ios/Packages/Transfers/Tests/TransfersTests/Reconnection.swift) exercita as corridas dentro dos testes existentes.

| Critério | Prova Linux |
| --- | --- |
| RV1–3 | `previewPool` usa FileBrowser e confere os bytes da nova origem no mesmo destino, em repouso e com PDF aberto. `errorsAndRetry` exercita Cancelar e Abrir sem enlace. |
| RV4 | `cancelBatch` retém o resultado do lote anterior e verifica entrega, troca de documento e saída durante a limpeza. |
| RV5 | `previewPool` preserva o PDF e a prévia nova após falha do leitor antigo e queda de outra prévia. |
| RV6 | `lastBlock` controla as duas ordens de Cancelar, trocar ou sair com queda. Confere nome, visualizador, tentativa e destino repetido. `openSurvivesDrop` e `previewPool` cobrem imagem e PDF. |
| RV7–8 | `mismatchEndsVisit` confere as duas ordens na reconexão, o leitor principal e a prévia, inclusive durante o fechamento. Um aviso tardio de VPN não substitui a divergência. `errorsAndRetry` descarta sucesso e falha comum substituídos. |
| RV9 | `errorsAndRetry` conta as aberturas de enlace e confere o destino e os bytes na repetição após o navegador reconectar. |
| RV10 | 27 testes e mutações originais mais as mutações de revisão. O adaptador real precisa respeitar a ordem de troca do enlace e liberar o fechamento pendente. |
