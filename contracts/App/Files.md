# Arquivos pela lista de Máquinas

A janela conserva a visita enquanto troca de pilha para painéis. O menu ⋯, o
menu de contexto e a ação de acessibilidade da Máquina oferecem Arquivos quando
há Acesso. O app de distribuição já guarda a confiança, mas só terá Acesso com
a consulta real. A opção fica ausente se não houver Acesso. A conexão de teste existe
só na configuração de simulador da Ponte. Nenhuma Máquina de exemplo consulta
a rede real.

## Propriedade e fim da visita

Cada visita cria um FileBrowser e um FilesLogin. Usa o usuário de login da
Máquina e um enlace SSH próprio de finalidade files. Não abre shell, comando,
tmux ou aba. Reconectar é um login novo, com a Máquina e o usuário que a regra de
[reabertura](README.md#reabrir-a-mesma-máquina) devolver. Arquivos não guarda
nada: Máquina, confiança e épocas vêm da composição de `DeviceComposition`. A
janela da visita reaproveita a confirmação de identidade e a página de Aprovação. Cada tentativa limpa o motivo anterior e tem um
identificador próprio. Uma resposta antiga não substitui uma pergunta nova.

SFTPVisit adapta FileChannels. O primeiro fim tipado é retido antes de
fechar o enlace. Assim, perder só o subsistema também acorda as operações em
voo. Em repouso, ninguém consulta o SFTP: a tela só descobre essa perda no
toque seguinte. A perda do enlace SSH acorda o observador ocioso. O cancelamento de uma consulta ultrapassada não
encerra o enlace. O grupo de leituras de links cancela as irmãs ao primeiro
fim. O Transporte é quem confirma EOF e rejeita uma página vazia sem EOF,
uma listagem incompleta e dados depois de EOF. A tela só publica a lista inteira.

Uma Máquina que não abre o SFTP termina em `sftpUnavailable`: a tela diz que
ela não oferece SFTP e só permite Fechar. Se o SFTP já tinha aberto na visita,
o mesmo motivo vira `sftpLost`. O título é “O acesso aos arquivos de aurora
caiu”, com a linha do caminho e Reconectar, que repete o pedido interrompido
ou, sem pedido, volta à pasta aberta. Se a reabertura não encontrar SFTP, vale
o texto de Máquina sem SFTP. É a regra do Android, em que a perda durante o uso
é `Disconnected` e só a abertura produz `SftpUnavailable`.

A identidade divergente abre o aviso obrigatório e bloqueia a visita. Se já
havia uma pasta aberta, fechar o aviso conserva a pasta, com as ações bloqueadas.
Remover a Máquina também impede reconectar. Quando a lista não permite saber
qual é a Máquina, a pasta fica à vista abaixo do aviso de
[escolha](README.md#reabrir-a-mesma-máquina): rola, mas nenhuma linha abre. A barra de caminho
desativada fica esmaecida, e só o nome da pasta aberta continua legível. Voltar sai da visita. A substituição já confirmada pela
pessoa tem aviso próprio e oferece Reconectar. Redefinir a confiança mantém a
visita aberta. O motivo de Acesso fica em memória por tentativa. Caminhos,
nomes e chaves são conteúdo da interface, sem registro em diagnóstico,
persistência de estado da janela ou mensagens das exceções.

## Navegação

O Voltar de entrada usa a pilha do sistema. Dentro da visita, o gesto da borda
só envia Voltar ao terminar. Durante a abertura ou Aprovação, Voltar cancela
a tentativa. Se já havia pasta, a lista fica e só o próximo Voltar refaz o
histórico. É a regra do iOS para que o gesto não mude de sentido com a fase.
A posição por pasta é guardada como índice e deslocamento. Ao sair, a janela
abandona a visita e suas posições, inclusive com o login ainda pendente.
Voltar à lista, escolher outra Máquina, Desconectar e sair do terminal com código zero (`exit`) encerram
também a visita que ficou escondida atrás da Sessão. Uma Sessão que não conecta, ou não reconecta,
não a encerra: o enlace dela está vivo. Fechar o aviso de identidade, da Sessão ou
da própria visita, também conserva a pasta escondida. Sair durante a confirmação de identidade
ou a Aprovação cancela o login e dispensa a folha sem responder à pergunta.

Antes da primeira lista, FileListing recebe nil. Não há mensagem de pasta
vazia enquanto a visita espera Aprovação ou a resposta do servidor. Após a
leitura, o navegador informa se omitiu nomes ocultos, mesmo quando não sobrou
nenhuma linha. Sem filhos além de ponto e dois pontos, a tela diz “Pasta vazia.”
Com filhos apenas ocultos, diz “Só há arquivos ocultos aqui.” e oferece
Mostrar ocultos. A distinção segue o Design. FilesScreen.kt no Android usa o
mesmo título nos dois casos e condiciona só a linha complementar ao filtro.

A pasta pessoal vem de realpath de ponto. Se a consulta falhar, um salto
absoluto ainda abre uma pasta. Depois disso, o primeiro salto com til volta a
consultar a pasta pessoal. O resultado válido serve aos próximos saltos.

A partir da lista, Arquivos ocupa o centro no iPad. A origem Sessão usa o
painel de 360 pt quando cabem 60 colunas, conforme WorkspaceLayout. O teste
usa uma Sessão de exemplo sem conexão. A janela estreita de 430 pt é simulada dentro do
iPad. A divisão de tela pelo sistema e o VoiceOver físico ficam para aceite
em aparelho.

Tocar em um arquivo mostra o nome e o tamanho confirmados e, para link,
o destino. Não há edição, gravação, download, envio, prévia ou exclusão.
Essas ações serão oferecidas quando as respectivas telas existirem.

## Textos e tamanhos

FilesNotice monta o aviso acima da lista: título, linha do caminho e ação. Uma
pasta sem permissão mostra “Sem permissão para ler”, a linha da pasta e Tentar
de novo.

Nomes e caminhos passam por FileLabel. Caracteres de controle, de direção e de
largura zero ficam visíveis, por exemplo como ‹U+202E›. Dentro de um emoji, os
caracteres que o compõem não mudam. Os bytes enviados ao servidor são sempre os
originais. O campo de caminho mostra o texto original, porque é ele que Ir
envia. O VoiceOver lê na linha o mesmo texto que ela mostra, com
os símbolos. Um nome que já contém o texto ‹U+202E› aparece como
‹U+2039›U+202E›.

FileLabel.wrap decide onde cada linha de um nome termina, porque o texto do
SwiftUI e o UILabel hifenizam palavras que não cabem no maior texto, e um hífen
que não existe no nome parece parte dele. Uma quebra em espaço não leva sinal.
Os ícones da linha crescem com o texto.

Na Aprovação e no aviso só o texto rola, e as ações ficam fixas. Enquanto houver
texto abaixo, os últimos 32 pt esmaecem e o indicador de rolagem pisca ao abrir.
Quando tudo cabe, nada aparece. O campo de caminho reserva 32 pt além da linha
para as duas alças de seleção, e a borda é desenhada fora do UITextField.

## Provas

FilesAccessTests e FilesLoginTests usam AccessTesting só no alvo de testes.
[check-client.sh](../PrivateRoute/check-client.sh) recusa a menção a eles no app e em qualquer outro alvo.
`test-code.sh` procura no app de Release e no de Prova a marca `TailtermAccessDoubles`, que só os dublês têm, e
`test-ci.sh` prova que ela o reprova.
FilesBridgeTests e FilesUITests usam a Ponte e o servidor SSH de loopback,
com árvore fictícia em memória e sem escrita. A pasta Interrompida perde a
conexão entre uma página e EOF uma vez por simulador. A pasta de duas leituras
só encerra o SFTP quando ambos os pedidos de READLINK chegaram.

O fluxo gravado em cada família abre duas pastas, consulta os dados do arquivo,
fecha a folha, volta à pasta anterior e fecha Arquivos. O segundo fluxo mostra
uma queda do SSH e outra só do acesso aos arquivos, com a retomada do mesmo alvo.
O salto inválido sai em captura. A lista permitida de mídias do CI inclui os quatro vídeos e as capturas com o prefixo files, além
das telas de galeria. A extração segue o procedimento do README desta pasta.

## CI

A suíte completa roda em paralelo em simuladores de iPhone e iPad hospedados no GitHub.
