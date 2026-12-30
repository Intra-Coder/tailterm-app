package transport

import (
	"bytes"
	"context"
	"io"
	"math/rand/v2"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

func immediateDownloadClock() time.Time { return time.Time{} }

func TestDownloadWindowRate(t *testing.T) {
	for _, test := range []struct {
		held    int
		elapsed time.Duration
		want    int
	}{
		{1, 0, 16},
		{1, 100 * time.Millisecond, 16},
		{1, 200 * time.Millisecond, 10},
		{1, 750 * time.Millisecond, 2},
		{1, 2 * time.Second, 1},
		{1, 4 * time.Second, 1},
		{4, time.Second, 8},
		{16, 4 * time.Second, 8},
		{16, 40 * time.Second, 1},
	} {
		if got := downloadWindow(test.held, test.elapsed); got != test.want {
			t.Errorf("%d reads in %s: got %d, want %d", test.held, test.elapsed, got, test.want)
		}
	}
}

// The fake link releases replies individually, and the synthetic clock advances
// only when the test advances it. The download runs through Next and Close.
func TestAdaptiveDownload(t *testing.T) {
	for _, mode := range []string{"slow", "slow-cancel", "fast", "changing", "early-end", "unknown-size", "error", "cancel"} {
		t.Run(mode, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				content := make([]byte, 34*blockSize+17)
				if mode == "early-end" {
					content = content[:2*blockSize+17]
				}
				random := rand.NewChaCha8([32]byte{})
				_, _ = random.Read(content)
				type request struct {
					offset int64
					reply  chan error
				}
				requests := make(chan request, window+1)
				open, stop := context.WithCancel(context.Background())
				// Leave room to observe a scheduler that exceeds the request limit.
				blocks := make(chan chan block, window+1)
				d := &Download{
					Attributes: &Attributes{HasSize: mode != "unknown-size", Size: int64(34*blockSize + 17)},
					f:          &Files{c: &Connection{done: make(chan struct{})}, closed: make(chan struct{})},
					open:       open, stop: stop, blocks: blocks,
				}
				defer d.Close()
				var elapsed atomic.Int64
				advance := func(by time.Duration) { elapsed.Add(int64(by)) }
				clock := func() time.Time { return time.Time{}.Add(time.Duration(elapsed.Load())) }
				stopped := make(chan struct{})
				go func() {
					defer close(stopped)
					d.read(func(ctx context.Context, data []byte, offset int64) (int, error) {
						reply := make(chan error, 1)
						requests <- request{offset, reply}
						select {
						case <-ctx.Done():
							return 0, ctx.Err()
						case err := <-reply:
							if err != nil {
								return 0, err
							}
						}
						if offset >= int64(len(content)) {
							return 0, io.EOF
						}
						n := copy(data, content[offset:])
						if n < len(data) {
							return n, io.EOF
						}
						return n, nil
					}, clock)
				}()
				type outcome struct {
					data []byte
					err  error
				}
				finished := make(chan outcome, 1)
				go func() {
					data, err := download(d)
					finished <- outcome{data, err}
				}()
				take := func(count int) []request {
					t.Helper()
					synctest.Wait()
					equal(t, len(requests), count)
					batch := make([]request, count)
					for i := range batch {
						batch[i] = <-requests
					}
					return batch
				}
				first := take(1)[0]
				equal(t, first.offset, 0)
				switch mode {
				case "slow", "slow-cancel":
					advance(4 * time.Second)
				case "fast":
					advance(100 * time.Millisecond)
				}
				first.reply <- nil

				switch mode {
				case "slow-cancel":
					take(1)
					d.Close()
					fails(t, (<-finished).err, CodeClosed)
					<-stopped
					return
				case "slow", "unknown-size":
					for i := 1; i <= 35; i++ {
						req := take(1)[0]
						equal(t, req.offset, int64(i*blockSize))
						advance(4 * time.Second)
						req.reply <- nil
					}
				case "fast", "changing", "error", "cancel":
					full := take(window)
					switch mode {
					case "cancel":
						d.Close()
						fails(t, (<-finished).err, CodeClosed)
						<-stopped
						return
					case "error":
						for _, req := range full {
							if req.offset == blockSize {
								req.reply <- failure(CodeFileFailed)
							}
						}
						got := <-finished
						fails(t, got.err, CodeFileFailed)
						if !bytes.Equal(got.data, content[:blockSize]) {
							t.Fatal("data before the failed block differed from source")
						}
						<-stopped
						return
					case "changing":
						advance(40 * time.Second)
					}
					// Reply out of file order, leaving the oldest read until last.
					for _, req := range full {
						if req.offset != blockSize {
							req.reply <- nil
						}
					}
					synctest.Wait()
					equal(t, len(requests), 0)
					for _, req := range full {
						if req.offset == blockSize {
							req.reply <- nil
						}
					}
					if mode == "changing" {
						next := take(1)[0]
						equal(t, next.offset, int64(17*blockSize))
						next.reply <- nil
					}
				}
				for {
					synctest.Wait()
					select {
					case got := <-finished:
						if !bytes.HasPrefix(content, got.data) {
							t.Fatal("download differed from source")
						}
						check(t, got.err)
						equal(t, len(got.data), len(content))
						return
					default:
						if len(requests) == 0 {
							t.Fatal("download stalled")
						}
						for len(requests) > 0 {
							(<-requests).reply <- nil
						}
					}
				}
			})
		})
	}
}

func TestAdaptiveDownloadShortReply(t *testing.T) {
	var second, third []byte
	link := &tap{fault: "short", change: func(request, reply []byte) [][]byte {
		if request[0] != 5 {
			return [][]byte{reply}
		}
		switch offset(request) {
		case blockSize:
			second = reply
		case 2 * blockSize:
			third = reply
		default:
			return [][]byte{reply}
		}
		if second == nil || third == nil {
			return nil
		}
		return [][]byte{third, second}
	}}
	_, files := openFiles(t, &peer{tap: link})
	name, content := sample(t, 3*blockSize+17)
	d, err := files.openDownload([]byte(name), immediateDownloadClock)
	check(t, err)
	got, err := soon2(t, func() ([]byte, error) { return download(d) })
	check(t, err)
	if !bytes.Equal(got, content) {
		t.Fatal("download differed from source")
	}
	refilled := false
	for _, read := range link.packets(5) {
		if offset(read) == blockSize+1000 {
			refilled = true
			equal(t, be.Uint32(read[len(read)-4:]), blockSize-1000)
		}
	}
	equal(t, refilled, true)
}
