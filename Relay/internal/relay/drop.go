package relay

import (
	"encoding/json"
	"fmt"
	"log"
	"net"
	"os"
	"path/filepath"
	"sort"
	"sync"
	"time"

	"github.com/owngoal-dev/iGhostVT/Relay/internal/protocol"
)

// Ephemeral relay drop zone: stores opaque client-encoded blobs held while any
// put/get session is open, expires them DropTTL later, and wipes on start/stop.

const dropManifest = "manifest.json"

type dropFile struct {
	entry   protocol.DropEntry
	holders int       // connections that put or got it and are still open
	expires time.Time // set when the last holder leaves; read only while holders is 0
	writing bool      // a connection is uploading it now
}

type dropZone struct {
	dir    string
	limits Limits
	log    *log.Logger

	mu     sync.Mutex
	files  map[string]*dropFile
	stored int64 // every file's stored bytes together, reserved ones included
	// sessions are the open drop connections, so a key rotation and the
	// relay stopping can end them.
	sessions map[net.Conn]bool
	closed   bool
	stop     chan struct{}
	done     chan struct{}
}

// newDropZone empties dir and starts the sweeper. A zero DropBytes turns the
// zone off: nil, and the drop role is refused.
func newDropZone(dir string, limits Limits, logger *log.Logger) (*dropZone, error) {
	if limits.DropBytes <= 0 {
		return nil, nil
	}
	if err := os.RemoveAll(dir); err != nil {
		return nil, fmt.Errorf("could not empty the drop zone: %w", err)
	}
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	z := &dropZone{
		dir:      dir,
		limits:   limits,
		log:      logger,
		files:    map[string]*dropFile{},
		sessions: map[net.Conn]bool{},
		stop:     make(chan struct{}),
		done:     make(chan struct{}),
	}
	if err := z.saveManifestLocked(); err != nil {
		return nil, err
	}
	go z.sweep()
	return z, nil
}

// close stops the sweeper and removes every file. Connections still open
// write to files that are gone; nothing reads them again.
func (z *dropZone) close() {
	z.mu.Lock()
	z.closed = true
	close(z.stop)
	z.files = map[string]*dropFile{}
	z.stored = 0
	z.mu.Unlock()
	z.endSessions()
	<-z.done
	os.RemoveAll(z.dir)
}

// endSessions closes every open drop connection; each lets go of what it
// held as it ends.
func (z *dropZone) endSessions() {
	z.mu.Lock()
	conns := make([]net.Conn, 0, len(z.sessions))
	for c := range z.sessions {
		conns = append(conns, c)
	}
	z.mu.Unlock()
	for _, c := range conns {
		c.Close()
	}
}

func (z *dropZone) sweep() {
	defer close(z.done)
	interval := z.limits.DropTTL / 4
	interval = min(max(interval, 10*time.Millisecond), 10*time.Second)
	ticker := time.NewTicker(interval)
	defer ticker.Stop()
	for {
		select {
		case <-z.stop:
			return
		case now := <-ticker.C:
			z.expire(now)
		}
	}
}

func (z *dropZone) expire(now time.Time) {
	z.mu.Lock()
	defer z.mu.Unlock()
	changed := false
	for id, f := range z.files {
		if f.holders == 0 && !now.Before(f.expires) {
			z.removeLocked(id, f)
			changed = true
			z.log.Printf("drop: %s expired", id)
		}
	}
	if changed {
		z.saveManifestOrLog()
	}
}

// removeLocked forgets a file and unlinks its blob. A download already
// reading it keeps the inode, and its bytes, until it finishes; the zone
// stops counting them now, which DropReserve's free-disk check covers.
func (z *dropZone) removeLocked(id string, f *dropFile) {
	delete(z.files, id)
	z.stored -= f.entry.Stored
	os.Remove(z.blobPath(id))
}

func (z *dropZone) blobPath(id string) string { return filepath.Join(z.dir, id) }

// saveManifestLocked writes every file's entry, replaced by a rename. Only
// for whoever looks at the volume: the relay itself reads it never.
func (z *dropZone) saveManifestLocked() error {
	data, err := json.MarshalIndent(struct {
		Files []protocol.DropEntry `json:"files"`
	}{z.entriesLocked()}, "", "  ")
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(z.dir, "."+dropManifest+".*")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	if _, err := tmp.Write(append(data, '\n')); err != nil {
		tmp.Close()
		return err
	}
	if err := tmp.Close(); err != nil {
		return err
	}
	return os.Rename(tmp.Name(), filepath.Join(z.dir, dropManifest))
}

func (z *dropZone) saveManifestOrLog() {
	if z.closed {
		return
	}
	if err := z.saveManifestLocked(); err != nil {
		z.log.Printf("drop: could not write the manifest: %v", err)
	}
}

func (z *dropZone) entriesLocked() []protocol.DropEntry {
	entries := make([]protocol.DropEntry, 0, len(z.files))
	for _, f := range z.files {
		e := f.entry
		if f.holders == 0 {
			at := f.expires.Unix()
			e.Expires = &at
		}
		entries = append(entries, e)
	}
	sort.Slice(entries, func(i, j int) bool {
		if entries[i].Created != entries[j].Created {
			return entries[i].Created < entries[j].Created
		}
		return entries[i].ID < entries[j].ID
	})
	return entries
}

// usage is the zone's file count and stored bytes, for `status`.
func (z *dropZone) usage() (files int, stored int64) {
	z.mu.Lock()
	defer z.mu.Unlock()
	return len(z.files), z.stored
}

// hasRoom is whether the disk keeps DropReserve free.
func (z *dropZone) hasRoom() bool {
	free, ok := freeBytes(z.dir)
	return !ok || free >= z.limits.DropReserve
}

// reserve counts n more bytes against the file and the zone before they
// are written; the reason they would not fit, otherwise. A file they would
// take past its own limit is removed.
func (z *dropZone) reserve(id string, n int64) string {
	if !z.hasRoom() {
		return protocol.ReasonFull
	}
	z.mu.Lock()
	defer z.mu.Unlock()
	f := z.files[id]
	switch {
	case f == nil:
		return protocol.ReasonUnknown
	case f.entry.Stored > z.limits.DropFileBytes-n:
		// It can never be finished; nothing should wait for it.
		z.removeLocked(id, f)
		z.saveManifestOrLog()
		return protocol.ReasonSize
	case z.stored > z.limits.DropBytes-n:
		return protocol.ReasonFull
	}
	f.entry.Stored += n
	z.stored += n
	return ""
}

func (z *dropZone) unreserve(id string, n int64) {
	z.mu.Lock()
	defer z.mu.Unlock()
	if f := z.files[id]; f != nil {
		f.entry.Stored -= n
		z.stored -= n
	}
}
