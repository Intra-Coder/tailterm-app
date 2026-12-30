# Sessões em abas no iOS

O app fornece uma instância de `SessionTabs` para todas as janelas. Cada cena
obtém seu `SessionTabWindow` por meio de `ConnectionScenes.keep(_:tabs:)`. A
chave vem da sessão do sistema. O registro mantém as abas em memória. Ao
fechar a janela, a conexão continua e a aba fica disponível para outra janela.

## Integração

- O fluxo de Máquinas, dos recentes e de Nova sessão usa o mesmo registro
  do processo. O atalho do ícone usa `WorkspaceNavigation.openOrResume(_:)`.
  O registro ordena as gravações de recentes pela ação na interface. O
  login aguarda a gravação dessa ação e segue em sua própria tentativa.
  `currentMachine` resolve
  a identidade na lista atual para Reconectar, aplicando as opções vigentes.
- `SessionTabSource.open` recebe a máquina, a grade e o comando em bytes.
  No app e no servidor de teste, `ConnectionWindow` apresenta as perguntas
  de Access da aba e abre o PTY por esse caminho autorizado. O dono pode
  trocar de aba enquanto uma pergunta aguarda sua resposta. O cancelamento
  encerra a tentativa a que a pergunta pertence. Um PTY que chega depois de
  a aba fechar é fechado sem ser apresentado. Com tmux automático, o pedido
  inclui o mesmo comando e a mesma tabela de rolagem que o Android.
- Máquinas usa `open(_:in:new:)` para cartão, recente e Nova sessão. A marca,
  o menu e o botão recebem `listActions(in:)`. `tabs(for:)`, `title(_:)` e
  `owner(of:)` fornecem as linhas de Sessão da lateral. Abrir uma aba
  reservada por outra janela ativa sua cena. A cena de destino chama
  `move(_:to:)` depois que a nova janela existe.
- `SessionTabsScreen.Actions` delega Máquinas, Arquivos, a folha de Teclas
  extras e a criação de janela à composição. A composição usa `show`,
  `back` e `arrange` para manter a rota e a área visível sincronizadas com
  o `Workspace`. Abrir Arquivos ou Tela remota conserva a reserva da Sessão.
  `setFocus` informa se o foco está em Máquinas, Arquivos ou no terminal.
  `focusMachine` e `focusFiles` pedem a restauração do foco na composição.
  Consumir o pedido depois de aplicá-lo.
- Ao fechar uma aba, o registro chama `Workspace.tabRemoved` uma vez com
  todas as janelas e a ordem anterior das abas. A próxima livre tem
  prioridade, seguida da livre mais próxima para trás. Se estiver em
  Arquivos, a substituta precisa ser da mesma máquina. A visita, sua pasta
  e seu estado pertencem à composição de Arquivos. A saída zero e o
  cancelamento da primeira Aprovação levam a Máquinas. Na reconexão,
  cancelar a Aprovação também volta à lista e mantém a aba, mesmo quando
  ainda não há saída.
- Remover uma Máquina retira todas as abas dela, inclusive as encerradas.
  A remoção de uma conexão viva passa pelo encerramento de Máquina removida
  antes de liberar a aba, como o fechamento por máquina no Android.
- `disconnection()` fornece à tela o conjunto de tentativas vivas que pode
  encerrar em grupo e informa se há comandos sujeitos à interrupção. A
  confirmação vale para essas tentativas. Uma conexão iniciada depois que
  o aviso abriu fica fora do pedido, assim como uma aba encerrada por erro.
- Cada aba tem um emulador próprio. Uma nova tentativa troca o transporte,
  reinicia os modos e conserva o emulador, a grade e a fonte. A troca de aba
  revoga a permissão de entrada local antes que outra a receba. Uma escrita
  que já chegou ao transporte pode terminar na conexão em que começou.

## Exemplo

No simulador Debug, `-sample-session-tabs` usa o registro, a política de
janelas e o terminal do app com um PTY em memória. Simulação libera uma
conexão ou colagem pendente, falha o próximo login, pede Aprovação, derruba
uma conexão, encerra com zero e abre outra janela no iPad. As capturas de
`SessionTabsUITests` são anexadas aos resultados dos testes. Claro, escuro e
a maior letra são selecionáveis. O exemplo e as opções de simulação são
compilados apenas no Debug do simulador.
