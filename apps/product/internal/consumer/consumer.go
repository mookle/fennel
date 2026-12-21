// Package consumer takes the order.accepted events that order publishes off
// product's queue on RabbitMQ, checks each one, and applies each valid one
// to the stock through Stock.
//
// The consumer connects in the background, so product starts and serves
// while the broker is down. It holds one connection, one channel and one
// consumer on the queue. When the connection goes, it logs the loss once at
// warning level and connects again after the reconnect interval, and it keeps
// trying until a connection opens. It logs the first failed attempt in a run
// of failures, and not the ones that follow, so a broker that stays down does
// not flood the log. Every log line replaces the password in the broker URL
// with [redacted].
package consumer

import (
	"context"
	"errors"
	"log/slog"
	"net"
	"net/url"
	"strings"
	"time"

	amqp "github.com/rabbitmq/amqp091-go"
)

// Queue is the queue product consumes. The broker declares it and binds it
// to fennel.events with the routing key order.accepted
// (rabbitmq/definitions.json), so product declares nothing (ADR-0034).
const Queue = "product.order.accepted"

const (
	// defaultReconnectInterval is the wait before the next connection
	// attempt, as in cart.
	defaultReconnectInterval = 2 * time.Second

	// dialTimeout bounds the TCP connect and the AMQP handshake, so a host
	// that never answers does not hold up a shutdown for long.
	dialTimeout = 5 * time.Second

	// closeTimeout bounds the close of the connection on shutdown.
	closeTimeout = 2 * time.Second

	// notifyWait is how long the consumer waits for the reason a connection
	// closed, once its deliveries stop.
	notifyWait = 500 * time.Millisecond

	// defaultCheckInterval is the pause between the end of one check of the
	// database and the start of the next, while Handle waits for it.
	defaultCheckInterval = 2 * time.Second

	// defaultCheckTimeout bounds one check of the database, so a database
	// that hangs counts as unreachable.
	defaultCheckTimeout = 2 * time.Second
)

// Database is the check Handle makes of the database when a write fails.
// *sql.DB is one.
type Database interface {
	PingContext(ctx context.Context) error
}

// Consumer consumes Queue. Run drives it, and Handle handles one delivery.
type Consumer struct {
	url               string
	password          string
	stock             Stock
	db                Database
	log               *slog.Logger
	reconnectInterval time.Duration
	checkInterval     time.Duration
	checkTimeout      time.Duration
}

// New returns a consumer that connects to the broker at url, an AMQP URL
// with the credentials, applies each valid message to stock, checks db when
// a write fails, and logs to log.
func New(url string, stock Stock, db Database, log *slog.Logger) *Consumer {
	c := &Consumer{
		url:               url,
		stock:             stock,
		db:                db,
		log:               log,
		reconnectInterval: defaultReconnectInterval,
		checkInterval:     defaultCheckInterval,
		checkTimeout:      defaultCheckTimeout,
	}
	if uri, err := amqp.ParseURI(url); err == nil {
		c.password = uri.Password
	}
	return c
}

// Run connects to the broker and consumes Queue until ctx is done, and
// reconnects whenever the connection goes. It handles one message at a time,
// so while Handle waits for an unreachable database, Run takes no other
// message, and once the database is back it carries on without a restart.
// When ctx is done it stops taking messages, finishes the one in hand,
// closes the connection, and returns. A write in hand runs to its own end,
// but a wait for the database ends at once and requeues its message. The
// broker requeues any message it delivered that product had not yet
// handled.
func (c *Consumer) Run(ctx context.Context) {
	failing := false
	for {
		s, err := c.connect(ctx)
		switch {
		case ctx.Err() != nil:
			if s != nil {
				s.close()
			}
			return
		case err != nil:
			if !failing {
				c.log.Warn("product: cannot connect to the broker", "reason", c.redact(err))
				failing = true
			}
		default:
			failing = false
			c.log.Info("product: connected to the broker", "queue", Queue)
			lost := c.consume(ctx, s.deliveries)
			if !lost {
				s.close()
				return
			}
			c.log.Warn("product: lost the connection to the broker", "reason", c.redact(s.reason()))
			s.close()
		}

		select {
		case <-ctx.Done():
			return
		case <-time.After(c.reconnectInterval):
		}
	}
}

// consume hands each delivery to Handle, one at a time, until ctx is done or
// the deliveries stop. It returns true when the deliveries stopped, which
// means the channel or the connection went. Once ctx is done it handles no
// further delivery. Handle gets ctx, so a wait for the database ends with
// it.
func (c *Consumer) consume(ctx context.Context, deliveries <-chan amqp.Delivery) (lost bool) {
	for {
		select {
		case <-ctx.Done():
			return false
		case d, ok := <-deliveries:
			if !ok {
				return true
			}
			if ctx.Err() != nil {
				return false
			}
			c.Handle(ctx, d)
		}
	}
}

// session is one open connection, its channel and the consumer on Queue.
type session struct {
	conn       *amqp.Connection
	deliveries <-chan amqp.Delivery
	connClosed chan *amqp.Error
	chClosed   chan *amqp.Error
}

// connect opens a connection and a channel, and starts consuming Queue with
// manual acks. A failure at any step closes what the earlier steps opened.
func (c *Consumer) connect(ctx context.Context) (*session, error) {
	conn, err := amqp.DialConfig(c.url, amqp.Config{Dial: dialer(ctx)})
	if err != nil {
		return nil, err
	}
	s := &session{conn: conn, connClosed: conn.NotifyClose(make(chan *amqp.Error, 1))}

	ch, err := conn.Channel()
	if err != nil {
		s.close()
		return nil, err
	}
	s.chClosed = ch.NotifyClose(make(chan *amqp.Error, 1))

	s.deliveries, err = ch.Consume(Queue, "", false, false, false, false, nil)
	if err != nil {
		s.close()
		return nil, err
	}
	return s, nil
}

// dialer opens the TCP connection, gives up when ctx is done, and bounds the
// handshake that follows. The client clears the deadline once the
// connection opens.
func dialer(ctx context.Context) func(network, addr string) (net.Conn, error) {
	return func(network, addr string) (net.Conn, error) {
		d := net.Dialer{Timeout: dialTimeout}
		conn, err := d.DialContext(ctx, network, addr)
		if err != nil {
			return nil, err
		}
		if err := conn.SetDeadline(time.Now().Add(dialTimeout)); err != nil {
			conn.Close()
			return nil, err
		}
		return conn, nil
	}
}

// reason says why the session's deliveries stopped: the error the broker or
// the client gave for the channel or the connection, or a plain statement
// when neither gave one in time.
func (s *session) reason() error {
	timeout := time.After(notifyWait)
	for s.connClosed != nil || s.chClosed != nil {
		select {
		case err, ok := <-s.connClosed:
			if ok && err != nil {
				return err
			}
			s.connClosed = nil
		case err, ok := <-s.chClosed:
			if ok && err != nil {
				return err
			}
			s.chClosed = nil
		case <-timeout:
			return errors.New("the deliveries stopped and the client gave no reason")
		}
	}
	return errors.New("the deliveries stopped and the client gave no reason")
}

// close closes the connection, and with it the channel. The broker requeues
// every message it delivered on the channel that was not acked.
func (s *session) close() {
	_ = s.conn.CloseDeadline(time.Now().Add(closeTimeout))
}

// redact renders err for a log line, with the password from the broker URL
// replaced, in its plain and its URL-encoded forms.
func (c *Consumer) redact(err error) string {
	text := err.Error()
	if c.password == "" {
		return text
	}
	for _, p := range []string{c.password, url.QueryEscape(c.password), url.PathEscape(c.password)} {
		text = strings.ReplaceAll(text, p, "[redacted]")
	}
	return text
}
