//go:build e2e

package ha_test

import (
	"strings"
	"testing"

	"github.com/netbirdio/helms/e2e/framework/netbird"
	"github.com/netbirdio/helms/e2e/shared"
)

// TestChart walks one HA installation through its life. Peers reach a random
// management and signal replica through the ingress, so the connections only
// work when the replicas share their state through Redis and NATS.
func TestChart(t *testing.T) {
	l := &shared.Lifecycle{Env: env, BackendImage: backendImage}
	shared.Run(t,
		shared.Step{Name: "management and signal run two replicas each, not single instance", Run: testReplicas},
		shared.Step{Name: "the flow receiver (two replicas) and the flow enricher run", Run: testFlow},
		shared.Step{Name: "the dashboard, the API, the IdP and the WebSocket proxies answer through the ingress", Run: l.HTTPRoutes},
		shared.Step{Name: "peers connect directly", Run: l.DirectConnection},
		shared.Step{Name: "peers connect through the relay", Run: l.RelayedConnection},
		shared.Step{Name: "new peers connect while a management and a signal replica are replaced", Run: testReplicaLoss},
		shared.Step{Name: "management keeps its peers across a restart of every replica", Run: l.ManagementRestart},
		shared.Step{Name: "peers on different relay pods connect", Run: l.PerPodRelays},
	)
}

// testReplicas checks management and signal ask for two replicas each, that
// both came up on the enterprise images, and that every management replica
// runs the enterprise server.
func testReplicas(t *testing.T) {
	for _, component := range []string{"management", "signal"} {
		replicas, err := env.DeploymentReplicas(t.Context(), "netbird-"+component)
		if err != nil {
			t.Fatal(err)
		}
		if replicas != 2 {
			t.Fatalf("netbird-%s asks for %d replicas, want 2", component, replicas)
		}
		if err := env.WaitDeploymentImage(t.Context(), "netbird-"+component, backendImage(component, env.DefaultVersion)); err != nil {
			t.Fatal(err)
		}
	}
	logs, err := env.ManagementLogs(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	if n := strings.Count(logs, "Starting CloudServer"); n < 2 {
		t.Fatalf(`want "Starting CloudServer" from both management replicas, got %d`, n)
	}
}

// testFlow checks the flow services come up on the enterprise images. The
// enricher reads the JetStream stream the receiver creates, so it stays
// ready only once the receiver has reached NATS. The suite's placeholder
// license makes the receiver reject the peers' events, so none are checked.
func testFlow(t *testing.T) {
	for component, want := range map[string]int32{"flow-receiver": 2, "flow-enricher": 1} {
		replicas, err := env.DeploymentReplicas(t.Context(), "netbird-"+component)
		if err != nil {
			t.Fatal(err)
		}
		if replicas != want {
			t.Fatalf("netbird-%s asks for %d replicas, want %d", component, replicas, want)
		}
		if err := env.WaitDeploymentImage(t.Context(), "netbird-"+component, backendImage(component, env.DefaultVersion)); err != nil {
			t.Fatal(err)
		}
	}
}

// testReplicaLoss deletes one management and one signal pod and, before their
// replacements are up, enrolls two new peers through the replicas left.
func testReplicaLoss(t *testing.T) {
	for _, component := range []string{"management", "signal"} {
		if err := env.RemoveOnePod(t.Context(), component); err != nil {
			t.Fatal(err)
		}
	}
	peers, err := env.StartPeers(t.Context(), false, "epsilon", "zeta")
	if err != nil {
		t.Fatal(err)
	}
	shared.RequireConnected(t, peers[0], peers[1], shared.ConnP2P)
	shared.RequireConnected(t, peers[1], peers[0], shared.ConnP2P)
	shared.RequirePeersListed(t, env, peers...)
	for _, component := range []string{"management", "signal"} {
		if err := env.WaitDeploymentImage(t.Context(), "netbird-"+component, backendImage(component, env.DefaultVersion)); err != nil {
			t.Fatal(err)
		}
	}
}

func backendImage(component, version string) string {
	if component == "relay" {
		return "netbirdio/relay:" + netbird.CommunityVersion(version)
	}
	return "ghcr.io/netbirdio/" + component + "-cloud:" + version
}
