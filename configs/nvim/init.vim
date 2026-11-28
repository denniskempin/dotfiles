set showmatch               " show matching
set ignorecase              " case insensitive
set smartcase               " case sensitive when search contains uppercase
set hlsearch                " highlight search
set incsearch               " incremental search
set number                  " show line numbers
set relativenumber          " show relative line numbers
set mouse=a                 " enable mouse click

if exists('*plug#begin')
    call plug#begin()
        Plug 'kaicataldo/material.vim', { 'branch': 'main' }
        Plug 'itchyny/lightline.vim'
    call plug#end()
endif

set termguicolors
let g:lightline = { 'colorscheme': 'material_vim' }
let g:material_theme_style = 'darker'
silent! colorscheme material
