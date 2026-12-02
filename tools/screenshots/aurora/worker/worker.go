// Package worker pulls jobs from the queue and runs them with a deadline.
package worker

import (
	"context"
	"errors"
	"fmt"
	"time"
)

// ErrTimeout is returned when a job outlives its deadline.
var ErrTimeout = errors.New("job timed out")

type Job struct {
	ID       int64
	Name     string
	Deadline time.Duration
}

type Runner func(ctx context.Context, j Job) error

// Pool runs up to Size jobs at once.
type Pool struct {
	Size    int
	Run     Runner
	results chan error
}

func NewPool(size int, run Runner) *Pool {
	return &Pool{Size: size, Run: run, results: make(chan error, size)}
}

func (p *Pool) Do(parent context.Context, jobs []Job) []error {
	sem := make(chan struct{}, p.Size)
	for _, j := range jobs {
		sem <- struct{}{}
		go func(j Job) {
			defer func() { <-sem }()
			ctx, cancel := context.WithTimeout(parent, j.Deadline)
			defer cancel()
			if err := p.Run(ctx, j); errors.Is(err, context.DeadlineExceeded) {
				p.results <- fmt.Errorf("%s: %w", j.Name, ErrTimeout)
			} else {
				p.results <- err
			}
		}(j)
	}
	errs := make([]error, 0, len(jobs))
	for range jobs {
		if err := <-p.results; err != nil {
			errs = append(errs, err)
		}
	}
	return errs
}
