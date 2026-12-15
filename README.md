# NetBird Helm charts

This repository holds the Helm chart for running self-hosted [NetBird](https://netbird.io) on Kubernetes. The NetBird team builds, tests and maintains it.

| Chart | What it installs | Guide |
| --- | --- | --- |
| [`netbird`](charts/netbird) | The NetBird server: management, signal, relay and the dashboard. One chart for the Community Edition and the Enterprise edition. | [Chart README](charts/netbird/README.md) |

Looking for the Kubernetes operator? Its chart lives in [netbirdio/kubernetes-operator](https://github.com/netbirdio/kubernetes-operator). See [the operator's guide](https://docs.netbird.io/use-cases/kubernetes).

## Install

The chart needs a credentials Secret and a values file before it installs. These two guides take you from an empty namespace to a connected peer:

- [Install NetBird on Kubernetes with Helm](https://docs.netbird.io/selfhosted/helm), for the Community Edition
- [Run NetBird Enterprise on Kubernetes with Helm](https://docs.netbird.io/selfhosted/enterprise/helm), for the Enterprise Commercial License

With the Secret and the values file in place, install from the OCI registry:

```bash
helm upgrade --install netbird oci://ghcr.io/netbirdio/helm-charts/netbird \
  --namespace netbird \
  -f values.yaml \
  --wait --timeout 10m
```

Or from the Helm repository:

```bash
helm repo add netbirdio https://netbirdio.github.io/helms
helm repo update
helm upgrade --install netbird netbirdio/netbird \
  --namespace netbird \
  -f values.yaml \
  --wait --timeout 10m
```

The chart installs no ingress controller and issues no certificates. It installs no PostgreSQL, NATS or Redis either: the Enterprise edition's Traffic Events Logging and high availability use the ones you run.

## Documentation

| Topic | Where |
| --- | --- |
| Every value, typed configuration and Secret references | [Configuration and secrets](charts/netbird/docs/configuration.md) |
| License, Traffic Events Logging, switching a Community release to Enterprise | [Enterprise edition](charts/netbird/docs/enterprise.md) |
| Several replicas of management and signal | [High availability](charts/netbird/docs/ha.md) |
| ingress-nginx, Traefik, Istio, OpenShift, rootless and high availability | [Examples](charts/netbird/examples) |
| Upgrading from chart 1.x | [Upgrade from 1.x](charts/netbird/README.md#upgrade-from-1x) |
| What changed in each version | [Releases](https://github.com/netbirdio/helms/releases) |

## Develop and test

You need Docker, [kind](https://kind.sigs.k8s.io), Helm and [Task](https://taskfile.dev). The end-to-end tests also need Go.

```bash
task dev:up        # a kind cluster with ingress-nginx and the chart installed
task chart:verify  # lint and render checks
task chart:e2e     # install the chart in kind and connect real NetBird peers
task dev:down      # delete the cluster
```

[Template development](charts/netbird/docs/development.md) explains where the templates are and how to change them. [End-to-end tests](e2e/README.md) explains the test suite.

## Contribute

Found a problem, or missing a value? [Open an issue](https://github.com/netbirdio/helms/issues/new) or a pull request. Run `task chart:verify` before you push.

## License

[BSD 3-Clause](LICENSE)
