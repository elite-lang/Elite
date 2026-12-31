#lang racket/base
(define (extend parent result)
  (make-readtable parent #\@ 'terminating-macro
                  (case-lambda
                    [(ch port) result]
                    [(ch port src line col pos)
                     (datum->syntax #f result (list src line col pos 1))])))
(define (test a b)
  (parameterize ([current-readtable (extend (extend #f a) b)])
    (displayln (read (open-input-string "@")))))
(test 'ref 'red)
(test 'red 'ref)
