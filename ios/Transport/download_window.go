package transport

import (
	"context"
	"sync"
	"sync/atomic"
	"time"
)

const readAhead = 2 * time.Second

// downloadWindow rounds down the number of blocks the link can return in two seconds.
func downloadWindow(inFlight int, elapsed time.Duration) int {
	if elapsed <= 0 {
		return window
	}
	blocks := float64(inFlight) * (float64(readAhead) / float64(elapsed))
	return int(min(window, max(1, blocks)))
}

type readSample struct {
	elapsed  time.Duration
	inFlight int
	ended    bool
}

// read queues blocks in file order. Completed reads count against the queue
// until sampled, but only unfinished reads count toward the measured rate.
func (d *Download) read(readAt func(context.Context, []byte, int64) (int, error), now func() time.Time) {
	var reads sync.WaitGroup
	var inFlight atomic.Int32
	defer func() {
		close(d.blocks)
		if d.open.Err() != nil {
			d.free()
		}
		reads.Wait()
	}()

	size, hasSize := d.Attributes.Size, d.Attributes.HasSize
	pending := make([]chan readSample, 0, window)
	target, offset, ended := 1, int64(0), false
	for {
		limit := target
		if !hasSize || offset > size {
			limit = 1
		}
		var queue chan chan block
		var result chan block
		if len(pending) < limit {
			queue = d.blocks
			result = make(chan block, 1)
		}
		var oldest chan readSample
		if len(pending) > 0 {
			oldest = pending[0]
		}

		select {
		case <-d.open.Done():
			return
		case <-d.f.closed:
			return
		case <-d.f.c.done:
			return
		case sample := <-oldest:
			copy(pending, pending[1:])
			pending = pending[:len(pending)-1]
			target = downloadWindow(sample.inFlight, sample.elapsed)
			ended = ended || sample.ended
		case queue <- result:
			at := offset
			offset += blockSize
			sample := make(chan readSample, 1)
			pending = append(pending, sample)
			held := int(inFlight.Add(1))
			reads.Go(func() {
				defer d.f.c.guard(new(error))
				data := make([]byte, blockSize)
				start := now()
				// ReadAtContext fills the rest of the block after a short reply.
				n, err := readAt(d.open, data, at)
				elapsed := now().Sub(start)
				inFlight.Add(-1)
				if err == nil && n != len(data) {
					err = failure(CodeFileFailed)
				}
				result <- block{data[:n], err}
				sample <- readSample{elapsed, held, err != nil}
			})
			if ended {
				return // one more block confirms the end, even past the reported size
			}
		}
	}
}
