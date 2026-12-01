package main

import (
	"flag"
	"log"
	"net"
	"net/http"
	"time"

	"golang.org/x/net/netutil"
	"twopchat/core/pkg/contactpresence"
)

func main() {
	listen := flag.String("listen", "127.0.0.1:40960", "TCP bind address")
	flag.Parse()
	listener, err := net.Listen("tcp", *listen)
	if err != nil {
		log.Fatal(err)
	}
	board := contactpresence.NewBoard(1024)
	go func() {
		for range time.Tick(5 * time.Second) {
			board.Sweep()
		}
	}()
	server := &http.Server{
		Handler: board, ReadHeaderTimeout: 3 * time.Second, ReadTimeout: 5 * time.Second,
		WriteTimeout: 5 * time.Second, IdleTimeout: 10 * time.Second, MaxHeaderBytes: 4096,
	}
	log.Printf("rendezvous listening on %s", listener.Addr())
	log.Fatal(server.Serve(netutil.LimitListener(listener, 64)))
}
