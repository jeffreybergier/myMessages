// mymessages-server provides loopback-only source access and opt-in durable
// replication. Real sending requires a separate explicit operator flag.
package main

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/netip"
	"os"
	"os/exec"
	"os/signal"
	"path/filepath"
	"strings"
	"syscall"
	"time"

	"mymessages/server/internal/api"
	"mymessages/server/internal/imsg"
	"mymessages/server/internal/replica"
)

func main() {
	if err := run(os.Args[1:], os.Stdout, os.Stderr); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func run(args []string, stdout, stderr io.Writer) error {
	flags := flag.NewFlagSet("mymessages-server", flag.ContinueOnError)
	flags.SetOutput(stderr)
	listen := flags.String("listen", "127.0.0.1:8098", "loopback IP:port only (0 chooses a free port)")
	imsgPath := flags.String("imsg", "imsg", "installed imsg executable, invoked without a shell")
	tokenPath := flags.String("token-file", "", "private file containing a 64-character hex bearer token")
	initToken := flags.String("init-token", "", "create a new 0600 token file and exit; never overwrite")
	storePath := flags.String("store", "", "private durable sync database (opt-in)")
	sourceIdentity := flags.String("source-generation", "", "operator label for this exact upstream database instance")
	enableSending := flags.Bool("enable-sending", false, "allow real iMessage dispatch; disabled by default")
	check := flags.Bool("check", false, "test CLI read access without starting HTTP; print no messages")
	timeout := flags.Duration("timeout", 10*time.Second, "deadline for a CLI operation, including queue wait")
	if err := flags.Parse(args); err != nil {
		if errors.Is(err, flag.ErrHelp) {
			return nil
		}
		return err
	}
	if flags.NArg() != 0 {
		return errors.New("unexpected positional arguments")
	}
	if *initToken != "" {
		if *check || *tokenPath != "" {
			return errors.New("--init-token cannot be combined with --check or --token-file")
		}
		if err := createToken(*initToken); err != nil {
			return err
		}
		fmt.Fprintln(stdout, "Created private token file; token not printed.")
		return nil
	}
	if *timeout < 100*time.Millisecond || *timeout > time.Minute {
		return errors.New("--timeout must be between 100ms and 1m")
	}
	path, err := exec.LookPath(*imsgPath)
	if err != nil {
		return errors.New("imsg executable not found; install it or supply --imsg")
	}
	if *enableSending && (*storePath == "" || *check) {
		return errors.New("sending requires --store and cannot be combined with --check")
	}
	client := imsg.New(path, "rpc")
	if *enableSending {
		client = imsg.NewSender(path, "rpc")
	}
	defer client.Close()
	if *check {
		return checkAccess(client, *timeout, stdout)
	}
	if err := loopbackAddress(*listen); err != nil {
		return err
	}
	token, err := readToken(*tokenPath)
	if err != nil {
		return err
	}
	listener, err := net.Listen("tcp", *listen)
	if err != nil {
		return fmt.Errorf("cannot start loopback listener: %w", err)
	}
	defer listener.Close()
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()
	var handler http.Handler = api.New(client, token, *timeout)
	var store *replica.Store
	var workerDone chan struct{}
	if *storePath != "" {
		store, err = replica.Open(*storePath, *sourceIdentity)
		if err != nil {
			return errors.New("cannot open durable store; check permissions and source generation")
		}
		workerDone = make(chan struct{})
		go func() {
			defer close(workerDone)
			ticker := time.NewTicker(5 * time.Second)
			defer ticker.Stop()
			for {
				work, cancel := context.WithTimeout(ctx, time.Minute)
				_ = store.Ingest(work, client)
				if *enableSending {
					_ = store.DispatchOne(work, client)
				}
				_ = store.ReconcileSome(work, client)
				_ = store.Prune(100000)
				cancel()
				select {
				case <-ctx.Done():
					return
				case <-ticker.C:
				}
			}
		}()
		watchDone := make(chan struct{})
		go func() {
			defer close(watchDone)
			for {
				cursor, _ := store.SourceCursor()
				watchErr := imsg.Watch(ctx, []string{path, "rpc"}, cursor, func(raw json.RawMessage) error {
					work, cancel := context.WithTimeout(ctx, *timeout)
					defer cancel()
					err := store.Event(work, client, raw)
					if err == nil {
						store.WatchReceived()
					}
					return err
				})
				store.WatchFailed(watchErr)
				select {
				case <-ctx.Done():
					return
				case <-time.After(5 * time.Second):
				}
			}
		}()
		defer func() { stop(); <-workerDone; <-watchDone; store.Close() }()
		handler = api.NewReplica(client, token, *timeout, store, *enableSending)
	}
	server := &http.Server{
		Handler:           handler,
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       5 * time.Second,
		WriteTimeout:      *timeout + 15*time.Second,
		IdleTimeout:       30 * time.Second,
		MaxHeaderBytes:    8 * 1024,
		BaseContext:       func(net.Listener) context.Context { return ctx },
		ErrorLog:          log.New(io.Discard, "", 0),
	}
	result := make(chan error, 1)
	go func() { result <- server.Serve(listener) }()
	fmt.Fprintf(stderr, "myMessages listening on %s; sending_enabled=%t; CLI access only\n", listener.Addr(), *enableSending)
	select {
	case err := <-result:
		return err
	case <-ctx.Done():
		shutdown, cancel := context.WithTimeout(context.Background(), 5*time.Second)
		defer cancel()
		if err := server.Shutdown(shutdown); err != nil {
			_ = server.Close()
			return errors.New("HTTP shutdown deadline exceeded")
		}
		return nil
	}
}

func loopbackAddress(address string) error {
	parsed, err := netip.ParseAddrPort(address)
	if err != nil || !parsed.Addr().IsLoopback() {
		return errors.New("this PoC accepts only a literal loopback IP:port; use an SSH tunnel for remote access")
	}
	return nil
}

func createToken(path string) error {
	bytes := make([]byte, 32)
	if _, err := rand.Read(bytes); err != nil {
		return errors.New("could not generate token")
	}
	if err := os.MkdirAll(filepath.Dir(path), 0700); err != nil {
		return errors.New("could not create token directory")
	}
	file, err := os.OpenFile(path, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return errors.New("could not create token file; it must not already exist")
	}
	_, writeErr := fmt.Fprintln(file, hex.EncodeToString(bytes))
	closeErr := file.Close()
	if writeErr != nil || closeErr != nil {
		return errors.New("could not finish token file; remove the incomplete file before retrying")
	}
	return nil
}

func readToken(path string) (string, error) {
	if path == "" {
		return "", errors.New("--token-file is required; create one using --init-token")
	}
	file, err := os.Open(path)
	if err != nil {
		return "", errors.New("could not open token file")
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
		return "", errors.New("token must be a regular file with no group or other permissions (chmod 600)")
	}
	contents, err := io.ReadAll(io.LimitReader(file, 129))
	if err != nil || len(contents) > 128 {
		return "", errors.New("invalid token file")
	}
	token := strings.TrimSpace(string(contents))
	decoded, err := hex.DecodeString(token)
	if err != nil || len(decoded) != 32 {
		return "", errors.New("token file must contain exactly 64 hex characters")
	}
	return token, nil
}

func checkAccess(client api.Caller, timeout time.Duration, stdout io.Writer) error {
	ctx, cancel := context.WithTimeout(context.Background(), timeout)
	defer cancel()
	report := struct {
		api.Status
		ChatListVerified bool   `json:"chat_list_verified"`
		SampleChatCount  int    `json:"sample_chat_count"`
		CheckError       string `json:"check_error,omitempty"`
	}{Status: api.Status{ReadOnly: true, AccessPath: "imsg rpc"}}
	failed := func(code string) error {
		report.CheckError = code
		if err := json.NewEncoder(stdout).Encode(report); err != nil {
			return err
		}
		return errors.New("imsg read-access check failed; the CLI still needs macOS Messages access in this launch context; no permissions were changed")
	}
	status, err := api.Probe(ctx, client)
	if err != nil {
		return failed("initialize_failed")
	}
	report.Status = status
	if !status.DatabaseReady {
		return failed("database_unavailable")
	}
	raw, err := client.Call(ctx, "chats.list", map[string]any{"limit": 1})
	if err != nil {
		return failed("chat_list_failed")
	}
	var result struct {
		Chats []json.RawMessage `json:"chats"`
	}
	if json.Unmarshal(raw, &result) != nil || result.Chats == nil {
		return failed("invalid_chat_list")
	}
	report.ChatListVerified = true
	report.SampleChatCount = len(result.Chats)
	return json.NewEncoder(stdout).Encode(report)
}
