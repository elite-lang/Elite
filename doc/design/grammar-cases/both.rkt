#lang racket/base
(module base racket/base
  (provide evalE x)
  (define x "x")
  (define-syntax-rule (evalE e) e))
(module ref racket/base
  (provide r)
  (define-syntax-rule (r) "ref"))
(module red racket/base
  (provide r)
  (define-syntax-rule (r) "red"))
(module wrap racket/base
  (provide wrap)
  (define-syntax-rule (wrap e) (string-append "wrap:" e)))
(require 'base 'ref 'wrap (prefix-in color: 'red))
(displayln (evalE (wrap (r))))
(displayln (evalE (wrap (color:r))))
(displayln (evalE (wrap x)))
