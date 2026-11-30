use std::collections::HashMap;
use std::net::Ipv4Addr;
use std::time::Duration;

use futures::stream::{FuturesUnordered, StreamExt};
use mdns_sd::{ServiceDaemon, ServiceEvent};
use serde::{Deserialize, Serialize};
use tokio::net::TcpStream;
use tokio::sync::broadcast;
use tokio_util::sync::CancellationToken;

use crate::utils::{is_not_self_ip, parse_mdns_endpoint_info};
use crate::DeviceType;

#[derive(Debug, Clone, Default, Deserialize, Serialize)]
pub struct EndpointInfo {
    pub fullname: String,
    pub id: String,
    pub name: Option<String>,
    pub ip: Option<String>,
    pub port: Option<String>,
    pub rtype: Option<DeviceType>,
    pub present: Option<bool>,
}

/// How long one address gets to answer before the device is left out of the list.
const PROBE_TIMEOUT: Duration = Duration::from_secs(5);

/// The first of a device's addresses that accepts a connection.
async fn probe(
    fullname: String,
    generation: u64,
    addresses: Vec<Ipv4Addr>,
    port: u16,
    name: String,
    rtype: DeviceType,
) -> (String, u64, Option<EndpointInfo>) {
    for ip in addresses {
        let ip_port = format!("{ip}:{port}");
        let answer = tokio::time::timeout(PROBE_TIMEOUT, TcpStream::connect(&ip_port)).await;
        if matches!(answer, Ok(Ok(_))) {
            let found = EndpointInfo {
                fullname: fullname.clone(),
                id: ip_port,
                name: Some(name),
                ip: Some(ip.to_string()),
                port: Some(port.to_string()),
                rtype: Some(rtype),
                present: Some(true),
            };
            return (fullname, generation, Some(found));
        }
    }
    (fullname, generation, None)
}

pub struct MDnsDiscovery {
    daemon: ServiceDaemon,
    sender: broadcast::Sender<EndpointInfo>,
}

impl MDnsDiscovery {
    pub fn new(sender: broadcast::Sender<EndpointInfo>) -> Result<Self, anyhow::Error> {
        let daemon = ServiceDaemon::new()?;

        Ok(Self { daemon, sender })
    }

    pub async fn run(self, ctk: CancellationToken) -> Result<(), anyhow::Error> {
        info!("MDnsDiscovery: service starting");

        let served = self.browse(ctk).await;

        // Always stop the daemon, or its thread and sockets outlive this search.
        if let Ok(done) = self.daemon.shutdown() {
            let _ = tokio::time::timeout(Duration::from_secs(2), done.recv_async()).await;
        }

        served
    }

    async fn browse(&self, ctk: CancellationToken) -> Result<(), anyhow::Error> {
        let service_type = "_FC9F5ED42C8A._tcp.local.";
        let receiver = self.daemon.browse(service_type)?;

        // Devices reported as present, by service name.
        let mut cache: HashMap<String, EndpointInfo> = HashMap::new();
        // Addresses being tried. Each runs beside the loop, so a device that never
        // answers holds up nobody else; the number marks the latest news of a service.
        let mut probes = FuturesUnordered::new();
        let mut latest: HashMap<String, u64> = HashMap::new();
        let mut generation = 0u64;

        loop {
            tokio::select! {
                _ = ctk.cancelled() => {
                    info!("MDnsDiscovery: tracker cancelled, breaking");
                    break;
                }
                r = receiver.recv_async() => {
                    match r {
                        Ok(ServiceEvent::ServiceResolved(info)) => {
                            // Leave out our own addresses.
                            let addresses: Vec<Ipv4Addr> = info
                                .get_addresses_v4()
                                .into_iter()
                                .filter(is_not_self_ip)
                                .collect();
                            if addresses.is_empty() {
                                continue;
                            }

                            // Decode the "n" text property
                            let Some(n) = info.get_property("n") else { continue };
                            let Ok((rtype, name)) = parse_mdns_endpoint_info(n.val_str()) else {
                                continue;
                            };
                            let name = name.unwrap_or_else(|| {
                                info.get_hostname()
                                    .trim_end_matches('.')
                                    .trim_end_matches(".local")
                                    .to_owned()
                            });

                            generation += 1;
                            let fullname = info.get_fullname().to_string();
                            latest.insert(fullname.clone(), generation);
                            probes.push(probe(fullname, generation, addresses, info.get_port(), name, rtype));
                        }
                        Ok(ServiceEvent::ServiceRemoved(_, fullname)) => {
                            trace!("ServiceRemoved: checking if should remove {}", fullname);
                            latest.remove(&fullname);
                            if let Some(old) = cache.remove(&fullname) {
                                info!("ServiceRemoved: Remove a previous service: {}", fullname);
                                self.gone(old.id);
                            }
                        }
                        Ok(_) => {}
                        // The daemon is gone; asking again would only spin.
                        Err(err) => return Err(err.into()),
                    }
                }
                Some((fullname, found_generation, found)) = probes.next(), if !probes.is_empty() => {
                    if latest.get(&fullname) != Some(&found_generation) {
                        continue;
                    }
                    let Some(found) = found else { continue };
                    info!("ServiceResolved: Resolved a new service: {:?}", found);
                    if let Some(old) = cache.insert(fullname, found.clone()) {
                        if old.id != found.id {
                            self.gone(old.id);
                        }
                    }
                    let _ = self.sender.send(found);
                }
            }
        }

        let _ = self.daemon.stop_browse(service_type);
        Ok(())
    }

    fn gone(&self, id: String) {
        let _ = self.sender.send(EndpointInfo {
            id,
            ..Default::default()
        });
    }
}
