<template>
  <div class="playtest">
    <strong>Arcade Playtest</strong>
    <button @click="refresh">Refresh</button>
    <div>{{ status.suite }} {{ status.index }}/{{ status.total }}</div>
    <div>{{ status.step }}</div>
    <div class="description">{{ status.description }}</div>
    <div v-if="remaining !== null">{{ remaining }} s left</div>
    <div>{{ status.say }}</div>
    <div>P {{ status.counts?.pass || 0 }} · F {{ status.counts?.fail || 0 }} · S {{ status.counts?.skip || 0 }}</div>
    <div class="last">{{ lastLabel }}<span v-if="showReason" class="reason">: {{ status.reason }}</span></div>
    <div v-if="status.question" class="question">
      <h3>Question</h3>
      <p>{{ status.question }}</p>
      <label>Note <input v-bng-text-input v-model="note" /></label>
      <button @click="answer('pass')">Pass</button>
      <button @click="answer('fail')">Fail</button>
      <button @click="answer('skip')">Skip</button>
    </div>
  </div>
</template>
<script setup>
import { ref, computed, onMounted, onUnmounted } from 'vue'
import { vBngTextInput } from '@/common/directives'
import { useEvents } from '@/services/events'
import { useBridge } from '@/bridge'
const { api } = useBridge()
const status = ref({})
const note = ref('')
const receivedAt = ref(Date.now())
const now = ref(Date.now())
const remaining = computed(() => status.value.remaining == null ? null : Math.max(0, Math.ceil(status.value.remaining - (now.value - receivedAt.value) / 1000)))
const showReason = computed(() => status.value.reason && /^(FAIL|SKIP) /.test(status.value.last || '') && status.value.last.endsWith(': ' + status.value.reason))
const lastLabel = computed(() => showReason.value ? status.value.last.slice(0, -String(status.value.reason).length - 2) : status.value.last)
let timer
useEvents().on('ArcadePlaytestStatus', data => { status.value = data || {}; receivedAt.value = Date.now(); now.value = receivedAt.value })
function refresh() { api.engineLua('if arcadePlaytest then arcadePlaytest.status() end') }
function answer(value) {
  const clean = note.value.replace(/[\x00-\x1f\x7f-\x9f]/g, '')
  const encoded = '"' + Array.from(new TextEncoder().encode(clean), byte => {
    if (byte === 34 || byte === 92) return '\\' + String.fromCharCode(byte)
    if (byte < 32 || byte > 126) return '\\' + String(byte).padStart(3, '0')
    return String.fromCharCode(byte)
  }).join('') + '"'
  api.engineLua(`if arcadePlaytest then arcadePlaytest.answer("${value}", ${encoded}, ${status.value.index}) end`)
  note.value = ''
}
onMounted(() => { refresh(); timer = setInterval(() => { now.value = Date.now() }, 1000) })
onUnmounted(() => clearInterval(timer))
</script>
<style scoped>
.playtest { height: 100%; box-sizing: border-box; overflow: auto; padding: 0.5rem; background: rgba(0, 0, 0, 0.8); color: white; }
button, input { background: #fff; color: #111; border: 1px solid #777; }
button { min-height: 2.5em; margin-right: 0.75em; }
.last { overflow-wrap: anywhere; max-height: 4em; overflow: auto; }
.description { color: #ccc; }
.reason { color: #ffd36a; }
.question { border: 2px solid #f5ca55; padding: 0.4rem; }
h3 { margin: 0; }
</style>
