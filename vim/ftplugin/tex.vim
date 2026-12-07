setlocal makeprg=pdflatex\ -file-line-error\ -interaction\ nonstopmode\ %

function! s:QfPDFOpen() abort
  if &filetype !=# 'tex'
    return
  endif

  let l:pdf = shellescape(expand('%:p:r') . '.pdf')
  if has('mac') && executable('open')
    let l:openpdf = '!open ' . l:pdf
  elseif executable('xdg-open')
    let l:openpdf = '!xdg-open ' . l:pdf
  elseif executable('gnome-open')
    let l:openpdf = '!gnome-open ' . l:pdf
  else
    execute 'cwindow'
    return
  endif

  let l:has_error = 0
  for l:item in getqflist()
    if l:item.valid != 0
      let l:has_error = 1
      break
    endif
  endfor

  if !l:has_error
    silent execute l:openpdf
  endif
  execute 'cwindow'
endfunction

augroup rc_tex_pdf
  autocmd!
  autocmd QuickfixCmdPost make call s:QfPDFOpen()
augroup END
