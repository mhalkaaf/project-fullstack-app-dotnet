using System.Diagnostics;
using System.Diagnostics.Metrics;

namespace OrderFlow.Shared;

public static class Telemetry
{
    public const string ActivitySourceName = "OrderFlow";
    public const string MeterName = "OrderFlow";

    public static readonly ActivitySource ActivitySource = new(ActivitySourceName);
    public static readonly Meter Meter = new(MeterName);

    public static readonly Counter<long> HttpRequests = Meter.CreateCounter<long>("orderflow_http_requests");
    // Durations are recorded in seconds, so bucket boundaries must be in seconds too.
    // Without this advice OpenTelemetry uses its millisecond defaults (0, 5, 10 ... 10000),
    // which puts every request in the 0-5 s bucket and makes p95 read as ~4.75 s.
    public static readonly Histogram<double> HttpDuration = Meter.CreateHistogram<double>(
        "orderflow_http_request_duration", "s", description: null, tags: null,
        advice: new InstrumentAdvice<double>
        {
            HistogramBucketBoundaries = [0.005, 0.01, 0.025, 0.05, 0.075, 0.1, 0.25, 0.5, 0.75, 1, 2.5, 5, 7.5, 10]
        });
    public static readonly Counter<long> OrdersCreated = Meter.CreateCounter<long>("orderflow_orders_created");
    public static readonly Counter<long> KafkaMessages = Meter.CreateCounter<long>("orderflow_kafka_messages");
    public static readonly Counter<long> OrdersProcessed = Meter.CreateCounter<long>("orderflow_orders_processed");
    public static readonly Histogram<double> OrderProcessingDuration = Meter.CreateHistogram<double>(
        "orderflow_order_processing_duration", "s", description: null, tags: null,
        advice: new InstrumentAdvice<double>
        {
            HistogramBucketBoundaries = [0.1, 0.25, 0.5, 1, 2.5, 5, 10, 30, 60, 120, 300]
        });
    public static readonly Counter<long> DeadLetters = Meter.CreateCounter<long>("orderflow_dead_letter");

    private static long _outboxPending;

    static Telemetry()
    {
        Meter.CreateObservableGauge("orderflow_outbox_pending", () => Volatile.Read(ref _outboxPending));
    }

    public static void SetOutboxPending(long value) => Interlocked.Exchange(ref _outboxPending, value);
}
