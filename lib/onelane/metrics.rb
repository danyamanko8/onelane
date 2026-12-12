# frozen_string_literal: true

module Onelane
  # The state of the queue in the Prometheus text format.
  class Metrics
    ESCAPES = { "\\" => "\\\\", "\"" => "\\\"", "\n" => "\\n" }.freeze
    private_constant :ESCAPES

    def initialize(broker)
      @broker = broker
    end

    def to_s
      stats = @broker.stats
      queues = @broker.queues
      [
        metric("jobs", "gauge", "Jobs by status", label(stats.slice(*Broker::STATUSES), "status")),
        metric("ready_jobs", "gauge", "Jobs that could start now",
               label(queues.transform_values { |queue| queue["ready"] }, "queue")),
        metric("wait_seconds", "gauge", "How long the first of them has been ready",
               label(queues.transform_values { |queue| queue["wait"] }, "queue")),
        *Broker::TOTALS.map do |name|
          metric("#{name}_total", "counter", "Jobs or attempts that ended as #{name}", { "" => stats.fetch(name) })
        end
      ].join
    end

    private

    def label(values, name)
      values.transform_keys { |value| %({#{name}="#{value.gsub(/["\\\n]/, ESCAPES)}"}) }
    end

    def metric(name, type, help, samples)
      name = "onelane_#{name}"
      lines = samples.map { |labels, value| "#{name}#{labels} #{value}\n" }
      "# HELP #{name} #{help}\n# TYPE #{name} #{type}\n#{lines.join}"
    end
  end
end
