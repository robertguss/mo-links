module Events
expose LinkEvent(..), links_topic, from_bookmark, start_broker, publish, stream_events
use HttpServer
use Json
use Process
use Store
use Web

links_topic = "links"

struct LinkEvent
  kind: Text
  link_id: Int
  canonical_url: Text
  title: Text
  domain: Text
  status: Text
  collection_id: Option(Int)
end

fn from_bookmark(kind: Text, link: Store.Bookmark) : LinkEvent
  LinkEvent(
    kind: kind,
    link_id: link.id,
    canonical_url: link.canonical_url,
    title: link.title,
    domain: link.domain,
    status: link.status,
    collection_id: link.collection_id
  )
end

fn start_broker(processes: Processes) : Result(Pid(Web.PubSubCmd(LinkEvent)), Process.SpawnError)
  Web.pubsub_start[LinkEvent](processes)
end

fn publish(broker: Option(Pid(Web.PubSubCmd(LinkEvent))), event: LinkEvent) : Unit
  case broker
    None: Unit
    Some(pid):
      case Web.pubsub_publish(pid, links_topic, event)
        Ok(_): Unit
        Error(_): Unit
      end
  end
end

fn stream_events(
  processes: Processes,
  broker: Pid(Web.PubSubCmd(LinkEvent)),
  stream: HttpServer.SseStream,
  max_events: Option(Int),
  ping_interval: Duration
) : Unit
  _ = case Process.with_mailbox[LinkEvent, Unit](
    processes,
    64,
    fn(pid, mb)
      case Web.pubsub_subscribe(processes, broker, links_topic, pid)
        Ok(_): Unit
        Error(_): return Unit
      end
      case stream.write_event(Some("connected"), None, "{\"status\":\"ok\"}")
        Ok(_): Unit
        Error(_):
          _ = case Web.pubsub_unsubscribe(broker, links_topic, pid)
            Ok(_): Unit
            Error(_): Unit
          end
          return Unit
      end
      var sent = 0
      while true
        case max_events
          Some(limit): break if sent >= limit
          None: Unit
        end
        case mb.receive(ping_interval)
          Ok(ev):
            payload = Json.encode(ev)
            case stream.write_event(Some(ev.kind), Some("#{ev.link_id}"), payload)
              Ok(_): sent += 1
              Error(_): break
            end
          Error(Process.TimedOut):
            case max_events
              Some(_): break
              None:
                case stream.ping
                  Ok(_): Unit
                  Error(_): break
                end
            end
          Error(Process.Closed): break
        end
      end
      _ = case Web.pubsub_unsubscribe(broker, links_topic, pid)
        Ok(_): Unit
        Error(_): Unit
      end
      Unit
    end
  )
    Ok(_): Unit
    Error(_): Unit
  end
  stream.close
end

test "Events broker publishes LinkEvent messages to subscribed mailboxes"
  procs = Processes.simulated(3)
  broker = case start_broker(procs)
    Ok(b): b
    Error(_): stop "start_broker failed"
  end

  ev = LinkEvent(
    kind: "link_saved",
    link_id: 42,
    canonical_url: "https://example.com/post",
    title: "Example Post",
    domain: "example.com",
    status: "pending",
    collection_id: None
  )

  got = case Process.with_mailbox[LinkEvent, Option(LinkEvent)](
    procs,
    8,
    fn(pid, mb)
      case Web.pubsub_subscribe(procs, broker, links_topic, pid)
        Ok(_): Unit
        Error(_): stop "subscribe failed"
      end
      publish(Some(broker), ev)
      received = case mb.receive(1.second)
        Ok(m): Some(m)
        Error(_): None
      end
      _ = case Web.pubsub_unsubscribe(broker, links_topic, pid)
        Ok(_): Unit
        Error(_): Unit
      end
      received
    end
  )
    Ok(v): v
    Error(_): stop "with_mailbox failed"
  end

  assert got == Some(ev)
  publish(None, ev)
  assert Web.pubsub_stop(procs, broker)
end
