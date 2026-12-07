if has('nvim-0.9')
  lua vim.loader.enable()
endif
set runtimepath^=~/.vim runtimepath+=~/.vim/after
let &packpath = &runtimepath
source ~/.vimrc
